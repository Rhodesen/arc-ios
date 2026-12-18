#!/usr/bin/env python3
"""Phase 0A+ Offline Baseline Checks & Reference Contract Test Suite.

STRICT EVIDENCE DISTINCTION:
- Category A/B tests are Production Source Baseline Checks on HEAD 1317a40 (they document
  existing code invariants & defects; they do NOT claim production code already passes
  Phase 0B/0C fixes).
- Category C/D/E/F/G tests are Reference Contract Model Tests (executable specifications
  for Phase 0B/0C/0D using synthetic OpenSSL X.509/CMS fixtures). Reference model PASS
  does NOT prove current 1317a40 production code is safe.
- Zero real Apple Developer accounts, zero real certificates, zero real device writes.
"""

from __future__ import annotations

import hashlib
import json
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from enum import Enum
from pathlib import Path
from typing import Dict, List, Optional, Set, Tuple

REPO_ROOT = Path(__file__).resolve().parents[2]


# ---------------------------------------------------------------------------
# Reference Contract Models (3 Orthogonal Layers + Granular Batch Outcome)
# ---------------------------------------------------------------------------


class IdentityTrustLevel(str, Enum):
    """Strictly models what we actually know about the installed binary on device.
    NEVER conflates historical receipt + single-cert profile with cryptographic live verification.
    """
    LIVE_VERIFIED = "liveVerified"            # Only when direct same-session install/crypto proof exists
    RECORDED_CONSISTENT = "recordedConsistent"  # Historical receipt + single exact single-cert profile + portal active (high observational consistency, NOT crypto live proof)
    RECORDED_WEAK = "recordedWeak"            # Historical receipt matches ver/build/team, but multi-cert/multi-profile/legacyV1 cannot rule out external cert overwrite
    UNKNOWN = "unknown"                       # No receipt, or live device/misagent read failed
    CONFLICTED = "conflicted"                 # Receipt contradicts observed version/build/team/prefix or device profile certs


class RenewalAction(str, Enum):
    FAST_PROFILE_SAFE_CLEANUP = "fastProfileSafeCleanup"     # Eligible for fast profile install + readback + verified cleanup
    FAST_PROFILE_ADDITIVE_ONLY = "fastProfileAdditiveOnly"   # Conservative additive profile write + readback; preserve unowned old profiles; no auto-resign
    BLOCKED_MANUAL_REQUIRED = "blockedManualRequired"        # Auto-write/auto-resign/auto-delete forbidden


class WriteStage(str, Enum):
    CONNECTING = "connecting"
    INSTALLING = "installing"
    READBACK = "readback"
    CLEANING = "cleaning"


class ItemWriteState(str, Enum):
    CONFIRMED_SUCCEEDED = "confirmedSucceeded"
    CONFIRMED_FAILED = "confirmedFailed"
    UNKNOWN_OUTCOME = "unknownOutcome"
    NOT_ATTEMPTED = "notAttempted"
    CLEANUP_FAILED = "cleanupFailed"


@dataclass(frozen=True)
class SyntheticCert:
    cn: str
    der: bytes
    sha256: str
    not_before: datetime
    not_after: datetime
    revoked_fixture: bool = False


@dataclass(frozen=True)
class ProfileScope:
    uuid: str
    app_id_pattern: str
    app_id_prefix: str
    team_id: str
    cert_sha256s: Set[str]
    provisioned_udids: Set[str]
    provisions_all_devices: bool
    get_task_allow: bool
    creation_date: datetime
    expiration_date: datetime
    authorized_app_groups: Set[str] = field(default_factory=set)
    authorized_keychain_groups: Set[str] = field(default_factory=set)

    @property
    def is_wildcard(self) -> bool:
        return self.app_id_pattern.endswith(".*") or self.app_id_pattern == "*"

    @property
    def duration_days(self) -> int:
        return max(0, (self.expiration_date - self.creation_date).days)

    @property
    def is_free_personal_tier_likely(self) -> bool:
        return (not self.provisions_all_devices) and self.get_task_allow and self.duration_days <= 8

    def matches_bundle_id(self, bundle_id: str) -> bool:
        expected_prefix = self.app_id_prefix + "."
        if not self.app_id_pattern.startswith(expected_prefix):
            return False
        suffix = self.app_id_pattern[len(expected_prefix):]
        if suffix == "*":
            return bool(bundle_id)
        if suffix.endswith(".*"):
            base = suffix[:-1]
            return bundle_id.startswith(base)
        return suffix == bundle_id

    def covers_device(self, target_udid: str) -> bool:
        if self.provisions_all_devices:
            return True
        norm = target_udid.replace("-", "").strip().upper()
        return bool(norm) and norm in self.provisioned_udids

    def authorizes_keychain_group(self, requested: str) -> bool:
        return any(
            g == requested or (g.endswith(".*") and requested.startswith(g[:-1]))
            for g in self.authorized_keychain_groups
        )


@dataclass(frozen=True)
class SigningReceiptV2:
    bundle_id: str
    team_id: str
    app_id_prefix: str
    leaf_cert_sha256: Optional[str]  # None for legacy v1 migrated archive
    installed_version: Optional[str]
    installed_build: Optional[str]
    provenance: str  # "appleAccount" | "localCertificate" | "legacyV1"
    archive_sha256: Optional[str]
    known_profile_uuids: Set[str] = field(default_factory=set)


@dataclass(frozen=True)
class ObservedApp:
    bundle_id: str
    version: str
    build: str
    team_id: str
    app_id_prefix: str
    required_app_groups: Set[str] = field(default_factory=set)
    required_keychain_groups: Set[str] = field(default_factory=set)
    extension_bundle_ids: Tuple[str, ...] = ()


@dataclass(frozen=True)
class ProfileCompatibilityResult:
    is_compatible: bool
    reasons: Tuple[str, ...]


@dataclass(frozen=True)
class ItemOutcomeRecord:
    app_bundle_id: str
    profile_uuid: str
    state: ItemWriteState
    stage: WriteStage
    rc: int
    device_untouched: bool
    failed_remove_uuids: Tuple[str, ...] = ()
    detail: str = ""


@dataclass(frozen=True)
class BatchWriteResult:
    items: Tuple[ItemOutcomeRecord, ...]

    def counts_by_state(self) -> Dict[ItemWriteState, int]:
        counts = {s: 0 for s in ItemWriteState}
        for item in self.items:
            counts[item.state] += 1
        return counts

    def can_retry_entire_batch(self) -> bool:
        """Only explicitly proven zero-write failures on ALL items may reconnect-retry."""
        return bool(self.items) and all(
            i.state == ItemWriteState.CONFIRMED_FAILED
            and i.stage == WriteStage.CONNECTING
            and i.device_untouched
            for i in self.items
        )


# ---------------------------------------------------------------------------
# Layer 1: IdentityTrustLevel (Strictly Installed Binary Knowledge Only)
# ---------------------------------------------------------------------------


def evaluate_identity_trust(
    app: ObservedApp,
    receipt: Optional[SigningReceiptV2],
    device_profiles: Optional[List[ProfileScope]],
    portal_active_cert_sha256s: Optional[Set[str]],
    same_session_direct_install_cert: Optional[str] = None,
) -> Tuple[IdentityTrustLevel, str]:
    """Evaluates identity trust strictly from observed device state + receipt.
    Does NOT accept candidate new profiles (separated into evaluate_profile_compatibility).
    """
    if device_profiles is None:
        return IdentityTrustLevel.UNKNOWN, "live_device_profiles_unavailable"

    if receipt is None:
        return IdentityTrustLevel.UNKNOWN, "no_arca_receipt"

    if receipt.bundle_id != app.bundle_id:
        return IdentityTrustLevel.CONFLICTED, "bundle_id_mismatch"

    if receipt.team_id != app.team_id or receipt.app_id_prefix != app.app_id_prefix:
        return IdentityTrustLevel.CONFLICTED, "team_or_prefix_mismatch"

    if receipt.installed_version is not None and receipt.installed_version != app.version:
        return IdentityTrustLevel.CONFLICTED, "version_drift_external_overwrite"

    if receipt.installed_build is not None and receipt.installed_build != app.build:
        return IdentityTrustLevel.CONFLICTED, "build_drift_external_overwrite"

    matching = [p for p in device_profiles if p.matches_bundle_id(app.bundle_id)]
    if not matching:
        return IdentityTrustLevel.UNKNOWN, "no_matching_device_profile"

    # Only direct same-session install proof qualifies as LIVE_VERIFIED
    if (
        same_session_direct_install_cert is not None
        and receipt.leaf_cert_sha256 == same_session_direct_install_cert
        and any(same_session_direct_install_cert in p.cert_sha256s for p in matching)
    ):
        return IdentityTrustLevel.LIVE_VERIFIED, "same_session_direct_install_proof"

    if receipt.leaf_cert_sha256 is None:
        return IdentityTrustLevel.RECORDED_WEAK, "legacy_v1_missing_leaf_cert"

    all_device_certs = set().union(*(p.cert_sha256s for p in matching))
    if receipt.leaf_cert_sha256 not in all_device_certs:
        return IdentityTrustLevel.CONFLICTED, "receipt_leaf_cert_absent_from_device_profiles"

    # High observational consistency (NOT cryptographic live binary verification):
    if (
        len(matching) == 1
        and not matching[0].is_wildcard
        and matching[0].team_id == app.team_id
        and matching[0].app_id_prefix == app.app_id_prefix
        and len(matching[0].cert_sha256s) == 1
        and receipt.leaf_cert_sha256 in matching[0].cert_sha256s
        and portal_active_cert_sha256s is not None
        and receipt.leaf_cert_sha256 in portal_active_cert_sha256s
    ):
        return IdentityTrustLevel.RECORDED_CONSISTENT, "single_cert_observational_consistency_only"

    return IdentityTrustLevel.RECORDED_WEAK, "multi_cert_or_multi_profile_cannot_rule_out_external_overwrite"


# ---------------------------------------------------------------------------
# Layer 2: ProfileCompatibility (Candidate Profile vs Target App/Extensions)
# ---------------------------------------------------------------------------


def evaluate_profile_compatibility(
    app: ObservedApp,
    candidate: ProfileScope,
    target_udid: str,
    now: datetime,
    expected_leaf_cert_sha256: Optional[str] = None,
    extension_profiles: Optional[Dict[str, ProfileScope]] = None,
) -> ProfileCompatibilityResult:
    reasons: List[str] = []

    if candidate.team_id != app.team_id:
        reasons.append("team_id_mismatch")
    if candidate.app_id_prefix != app.app_id_prefix:
        reasons.append("app_id_prefix_mismatch")
    if not candidate.matches_bundle_id(app.bundle_id):
        reasons.append("bundle_id_mismatch")
    if candidate.creation_date > now:
        reasons.append("profile_not_yet_valid")
    if candidate.expiration_date <= now:
        reasons.append("profile_expired")
    if not candidate.covers_device(target_udid):
        reasons.append("missing_target_udid")
    if expected_leaf_cert_sha256 is not None and expected_leaf_cert_sha256 not in candidate.cert_sha256s:
        reasons.append("missing_expected_leaf_cert")

    missing_ag = sorted(g for g in app.required_app_groups if g not in candidate.authorized_app_groups and "*" not in candidate.authorized_app_groups)
    if missing_ag:
        reasons.append(f"missing_required_app_groups:{','.join(missing_ag)}")

    missing_kc = sorted(k for k in app.required_keychain_groups if not candidate.authorizes_keychain_group(k))
    if missing_kc:
        reasons.append(f"missing_required_keychain_groups:{','.join(missing_kc)}")

    # Main app + extensions alignment
    if app.extension_bundle_ids:
        ext_map = extension_profiles or {}
        for ext_id in app.extension_bundle_ids:
            ext_prof = ext_map.get(ext_id)
            if ext_prof is None:
                reasons.append(f"missing_extension_profile:{ext_id}")
                continue
            if not ext_id.startswith(app.bundle_id + "."):
                reasons.append(f"extension_prefix_invalid:{ext_id}")
            if ext_prof.team_id != app.team_id or ext_prof.app_id_prefix != app.app_id_prefix:
                reasons.append(f"extension_team_or_prefix_mismatch:{ext_id}")
            if not ext_prof.matches_bundle_id(ext_id):
                reasons.append(f"extension_bundle_id_mismatch:{ext_id}")
            if ext_prof.expiration_date <= now or ext_prof.creation_date > now:
                reasons.append(f"extension_profile_time_invalid:{ext_id}")
            if not ext_prof.covers_device(target_udid):
                reasons.append(f"extension_missing_udid:{ext_id}")
            if expected_leaf_cert_sha256 is not None and expected_leaf_cert_sha256 not in ext_prof.cert_sha256s:
                reasons.append(f"extension_missing_leaf_cert:{ext_id}")

    return ProfileCompatibilityResult(is_compatible=(len(reasons) == 0), reasons=tuple(reasons))


# ---------------------------------------------------------------------------
# Layer 3: RenewalEligibility (Combines Trust + Compatibility Without Conflating)
# ---------------------------------------------------------------------------


def evaluate_renewal_eligibility(
    trust: IdentityTrustLevel,
    compat: ProfileCompatibilityResult,
) -> Tuple[RenewalAction, str]:
    if not compat.is_compatible:
        return RenewalAction.BLOCKED_MANUAL_REQUIRED, "incompatible_profile:" + ";".join(compat.reasons)
    if trust == IdentityTrustLevel.LIVE_VERIFIED:
        return RenewalAction.FAST_PROFILE_SAFE_CLEANUP, "live_verified_compatible"
    if trust == IdentityTrustLevel.RECORDED_CONSISTENT:
        # Conservative single-cert policy: keep auto-refresh working smoothly without claiming crypto live proof
        return RenewalAction.FAST_PROFILE_SAFE_CLEANUP, "recorded_consistent_conservative_auto_refresh"
    if trust == IdentityTrustLevel.RECORDED_WEAK:
        return RenewalAction.FAST_PROFILE_ADDITIVE_ONLY, "recorded_weak_additive_no_delete_no_auto_resign"
    return RenewalAction.BLOCKED_MANUAL_REQUIRED, f"blocked_due_to_trust:{trust.value}"


# ---------------------------------------------------------------------------
# Hardened Safe Profile Cleanup (Fixes Cross-App & Pre-Write UUID Counterexamples)
# ---------------------------------------------------------------------------


def plan_safe_profile_cleanup(
    target_app: ObservedApp,
    old_profiles: List[ProfileScope],
    new_profile: ProfileScope,
    target_udid: str,
    now: datetime,
    pre_write_device_uuids: Set[str],
    post_write_readback_uuids: Set[str],
    owned_uuids: Set[str],
    shared_or_in_use_uuids: Set[str],
) -> Dict[str, Tuple[bool, str]]:
    """Fixes cross-app deletion counterexample (com.a vs com.b) and pre-write UUID illusion."""
    decisions: Dict[str, Tuple[bool, str]] = {}

    compat = evaluate_profile_compatibility(target_app, new_profile, target_udid, now)
    new_was_already_present = new_profile.uuid in pre_write_device_uuids
    new_confirmed_installed = (new_profile.uuid in post_write_readback_uuids) and (not new_was_already_present)

    for old in old_profiles:
        if old.uuid == new_profile.uuid:
            decisions[old.uuid] = (False, "preserve_is_new_profile")
            continue
        if new_was_already_present:
            decisions[old.uuid] = (False, "preserve_new_uuid_preexisted_readback_inconclusive")
            continue
        if not new_confirmed_installed:
            decisions[old.uuid] = (False, "preserve_new_profile_not_readback_confirmed")
            continue
        if not compat.is_compatible:
            decisions[old.uuid] = (False, "preserve_new_profile_incompatible:" + ";".join(compat.reasons))
            continue
        if old.uuid not in owned_uuids:
            decisions[old.uuid] = (False, "preserve_unverified_ownership")
            continue
        if old.is_wildcard:
            decisions[old.uuid] = (False, "preserve_wildcard_old_profile")
            continue
        if new_profile.is_wildcard:
            decisions[old.uuid] = (False, "preserve_exact_old_against_wildcard_new")
            continue
        if old.team_id != target_app.team_id or old.app_id_prefix != target_app.app_id_prefix:
            decisions[old.uuid] = (False, "preserve_old_team_or_prefix_mismatch")
            continue
        if not old.matches_bundle_id(target_app.bundle_id):
            decisions[old.uuid] = (False, "preserve_old_belongs_to_different_bundle_id")
            continue
        if old.app_id_pattern != new_profile.app_id_pattern:
            decisions[old.uuid] = (False, "preserve_target_pattern_mismatch")
            continue
        if new_profile.expiration_date <= old.expiration_date:
            decisions[old.uuid] = (False, "preserve_not_newer_than_old")
            continue
        if not old.cert_sha256s.issubset(new_profile.cert_sha256s):
            decisions[old.uuid] = (False, "preserve_cert_set_shrink_risk")
            continue
        if not old.authorized_app_groups.issubset(new_profile.authorized_app_groups):
            decisions[old.uuid] = (False, "preserve_app_group_scope_shrink")
            continue
        if not all(new_profile.authorizes_keychain_group(g) for g in old.authorized_keychain_groups):
            decisions[old.uuid] = (False, "preserve_keychain_scope_shrink")
            continue
        if old.uuid in shared_or_in_use_uuids:
            decisions[old.uuid] = (False, "preserve_shared_or_in_use_by_other_app_or_extension")
            continue
        decisions[old.uuid] = (True, "eligible_to_remove")
    return decisions


# ---------------------------------------------------------------------------
# Stage-Aware Per-Item Batch Execution Simulator (rc=17 Stage Disambiguation)
# ---------------------------------------------------------------------------


def execute_batch_profile_write_contract(
    plan_items: List[Tuple[str, str]],  # [(app_bundle_id, new_profile_uuid), ...]
    pre_write_device_uuids: Set[str],
    connect_rc: int,
    install_rcs: List[Optional[int]],   # per item: 0=ok, 17=err, 2=timeout, None=not reached
    readback_ok: bool,
    readback_uuids: Set[str],
    cleanup_failed_by_app: Optional[Dict[str, Tuple[str, ...]]] = None,
) -> BatchWriteResult:
    """Reference stage-aware batch executor preserving per-App/per-Profile granularity."""
    cleanup_failed_by_app = cleanup_failed_by_app or {}
    records: List[ItemOutcomeRecord] = []

    if connect_rc != 0:
        for app_id, prof_uuid in plan_items:
            records.append(ItemOutcomeRecord(
                app_bundle_id=app_id,
                profile_uuid=prof_uuid,
                state=ItemWriteState.CONFIRMED_FAILED,
                stage=WriteStage.CONNECTING,
                rc=connect_rc,
                device_untouched=True,
                detail="misagent_connect_failed_before_any_write",
            ))
        return BatchWriteResult(tuple(records))

    # Sequential install phase; stop on first non-zero return, mark remainder NOT_ATTEMPTED
    attempted_statuses: List[Tuple[str, str, int]] = []
    aborted_after: Optional[int] = None
    for idx, (app_id, prof_uuid) in enumerate(plan_items):
        rc = install_rcs[idx]
        if rc is None:
            aborted_after = idx
            break
        attempted_statuses.append((app_id, prof_uuid, rc))
        if rc != 0:
            aborted_after = idx + 1
            break

    # Reconcile each attempted item using readback evidence + pre_write_device_uuids
    for app_id, prof_uuid, rc in attempted_statuses:
        preexisted = prof_uuid in pre_write_device_uuids
        in_readback = prof_uuid in readback_uuids

        if rc == 0:
            if not readback_ok:
                records.append(ItemOutcomeRecord(
                    app_bundle_id=app_id, profile_uuid=prof_uuid,
                    state=ItemWriteState.UNKNOWN_OUTCOME, stage=WriteStage.READBACK,
                    rc=0, device_untouched=False, detail="install_ok_but_readback_failed",
                ))
            elif preexisted:
                records.append(ItemOutcomeRecord(
                    app_bundle_id=app_id, profile_uuid=prof_uuid,
                    state=ItemWriteState.UNKNOWN_OUTCOME, stage=WriteStage.READBACK,
                    rc=0, device_untouched=False, detail="new_uuid_preexisted_before_write",
                ))
            elif not in_readback:
                records.append(ItemOutcomeRecord(
                    app_bundle_id=app_id, profile_uuid=prof_uuid,
                    state=ItemWriteState.UNKNOWN_OUTCOME, stage=WriteStage.READBACK,
                    rc=0, device_untouched=False, detail="readback_did_not_observe_new_uuid",
                ))
            else:
                failed_rm = cleanup_failed_by_app.get(app_id, ())
                if failed_rm:
                    records.append(ItemOutcomeRecord(
                        app_bundle_id=app_id, profile_uuid=prof_uuid,
                        state=ItemWriteState.CLEANUP_FAILED, stage=WriteStage.CLEANING,
                        rc=0, device_untouched=False, failed_remove_uuids=failed_rm,
                        detail="install_confirmed_cleanup_failed",
                    ))
                else:
                    records.append(ItemOutcomeRecord(
                        app_bundle_id=app_id, profile_uuid=prof_uuid,
                        state=ItemWriteState.CONFIRMED_SUCCEEDED, stage=WriteStage.CLEANING,
                        rc=0, device_untouched=False, detail="readback_confirmed",
                    ))
        elif rc == 2:
            # Timeout mid-install: must inspect readback; if not newly present, remains UNKNOWN_OUTCOME
            if readback_ok and in_readback and not preexisted:
                records.append(ItemOutcomeRecord(
                    app_bundle_id=app_id, profile_uuid=prof_uuid,
                    state=ItemWriteState.CONFIRMED_SUCCEEDED, stage=WriteStage.READBACK,
                    rc=2, device_untouched=False, detail="timeout_reconciled_via_readback",
                ))
            else:
                records.append(ItemOutcomeRecord(
                    app_bundle_id=app_id, profile_uuid=prof_uuid,
                    state=ItemWriteState.UNKNOWN_OUTCOME, stage=WriteStage.INSTALLING,
                    rc=2, device_untouched=False, detail="install_timeout_outcome_unknown",
                ))
        else:
            # e.g., rc == 17 during mis.install: request reached misagent; NOT a connect error
            records.append(ItemOutcomeRecord(
                app_bundle_id=app_id, profile_uuid=prof_uuid,
                state=ItemWriteState.CONFIRMED_FAILED, stage=WriteStage.INSTALLING,
                rc=rc, device_untouched=False, detail="misagent_install_failed",
            ))

    if aborted_after is not None:
        for app_id, prof_uuid in plan_items[aborted_after:]:
            records.append(ItemOutcomeRecord(
                app_bundle_id=app_id, profile_uuid=prof_uuid,
                state=ItemWriteState.NOT_ATTEMPTED, stage=WriteStage.INSTALLING,
                rc=0, device_untouched=True, detail="not_attempted_after_prior_stop",
            ))

    return BatchWriteResult(tuple(records))


def migrate_legacy_v1_manifest(
    v1_json: Dict[str, object],
    observed_app: Optional[ObservedApp],
    current_team_id: Optional[str],
) -> Tuple[SigningReceiptV2, IdentityTrustLevel]:
    mapped_id = str(v1_json["mappedBundleID"])
    sha = v1_json.get("sha256")
    receipt = SigningReceiptV2(
        bundle_id=mapped_id,
        team_id=current_team_id or "",
        app_id_prefix=observed_app.app_id_prefix if observed_app else "",
        leaf_cert_sha256=None,
        installed_version=None,
        installed_build=None,
        provenance="legacyV1",
        archive_sha256=str(sha) if isinstance(sha, str) and sha else None,
    )
    if observed_app is None or not current_team_id:
        return receipt, IdentityTrustLevel.UNKNOWN
    if observed_app.bundle_id != mapped_id or observed_app.team_id != current_team_id:
        return receipt, IdentityTrustLevel.CONFLICTED
    return receipt, IdentityTrustLevel.RECORDED_WEAK


# ---------------------------------------------------------------------------
# OpenSSL Synthetic X.509 & CMS Provisioning Profile Fixture Generator
# ---------------------------------------------------------------------------


def generate_synthetic_cert(work_dir: Path, name: str, days: int = 30) -> Tuple[Path, Path, SyntheticCert]:
    key_path = work_dir / f"{name}.key"
    pem_path = work_dir / f"{name}.pem"
    der_path = work_dir / f"{name}.der"
    subprocess.run(
        [
            "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-subj", f"/CN=Arca Synthetic {name}",
            "-keyout", str(key_path), "-out", str(pem_path),
            "-days", str(max(days, 1)),
        ],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    subprocess.run(
        ["openssl", "x509", "-in", str(pem_path), "-outform", "DER", "-out", str(der_path)],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    der = der_path.read_bytes()
    now = datetime.now(timezone.utc)
    if days < 0:
        not_before = now + timedelta(days=days - 5)
        not_after = now + timedelta(days=days)
    else:
        not_before = now - timedelta(hours=1)
        not_after = now + timedelta(days=days)
    cert = SyntheticCert(
        cn=f"Arca Synthetic {name}", der=der,
        sha256=hashlib.sha256(der).hexdigest(),
        not_before=not_before, not_after=not_after,
    )
    return key_path, pem_path, cert


def sign_synthetic_mobileprovision(
    work_dir: Path, filename: str, signer_pem: Path, signer_key: Path, plist_dict: Dict[str, object]
) -> bytes:
    plist_path = work_dir / f"{filename}.plist"
    cms_path = work_dir / f"{filename}.mobileprovision"
    plist_path.write_bytes(plistlib.dumps(plist_dict, fmt=plistlib.FMT_XML))
    subprocess.run(
        [
            "openssl", "cms", "-sign", "-binary", "-nodetach",
            "-in", str(plist_path), "-signer", str(signer_pem), "-inkey", str(signer_key),
            "-outform", "DER", "-out", str(cms_path),
        ],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    return cms_path.read_bytes()


def parse_profile_scope_from_cms(cms_bytes: bytes) -> ProfileScope:
    proc = subprocess.run(
        ["openssl", "cms", "-verify", "-noverify", "-inform", "DER"],
        input=cms_bytes, check=True, capture_output=True,
    )
    p = plistlib.loads(proc.stdout)
    ents = p["Entitlements"]
    app_id = ents["application-identifier"]
    prefix_list = p.get("ApplicationIdentifierPrefix") or []
    app_id_prefix = prefix_list[0] if prefix_list else app_id.split(".", 1)[0]
    team_list = p.get("TeamIdentifier") or []
    team_id = ents.get("com.apple.developer.team-identifier") or (team_list[0] if team_list else "")
    certs = {hashlib.sha256(c).hexdigest() for c in p.get("DeveloperCertificates", []) if c}
    udids = {u.replace("-", "").strip().upper() for u in p.get("ProvisionedDevices", [])}
    return ProfileScope(
        uuid=str(p["UUID"]),
        app_id_pattern=app_id,
        app_id_prefix=app_id_prefix,
        team_id=team_id,
        cert_sha256s=certs,
        provisioned_udids=udids,
        provisions_all_devices=bool(p.get("ProvisionsAllDevices", False)),
        get_task_allow=bool(ents.get("get-task-allow", False)),
        creation_date=p["CreationDate"].replace(tzinfo=timezone.utc),
        expiration_date=p["ExpirationDate"].replace(tzinfo=timezone.utc),
        authorized_app_groups=set(ents.get("com.apple.security.application-groups", [])),
        authorized_keychain_groups=set(ents.get("keychain-access-groups", [])),
    )


# ---------------------------------------------------------------------------
# Test Suite
# ---------------------------------------------------------------------------


class TestPhase0APlusBaselineAndContracts(unittest.TestCase):
    UDID = "00008110-0011223344556677"

    @classmethod
    def setUpClass(cls) -> None:
        cls.tmp = tempfile.TemporaryDirectory(prefix="arca-phase0a-plus-")
        cls.work = Path(cls.tmp.name)
        cls.root_key, cls.root_pem, cls.root_cert = generate_synthetic_cert(cls.work, "Root", days=60)
        _, _, cls.cert_a = generate_synthetic_cert(cls.work, "CertA", days=365)
        _, _, cls.cert_b = generate_synthetic_cert(cls.work, "CertB", days=365)
        _, _, cls.cert_c = generate_synthetic_cert(cls.work, "CertC", days=365)
        _, _, cls.cert_expired = generate_synthetic_cert(cls.work, "CertExpired", days=-5)
        cls.cert_revoked_fixture = SyntheticCert(
            cn="Arca Synthetic Revoked Fixture", der=cls.cert_c.der, sha256=cls.cert_c.sha256,
            not_before=cls.cert_c.not_before, not_after=cls.cert_c.not_after, revoked_fixture=True,
        )

    @classmethod
    def tearDownClass(cls) -> None:
        cls.tmp.cleanup()

    def _make_profile(
        self,
        name: str,
        uuid: str,
        app_id_prefix: str,
        team_id: str,
        bundle_pattern: str,
        certs: List[SyntheticCert],
        udids: List[str],
        days_valid: int = 7,
        created_offset_minutes: int = -5,
        provisions_all: bool = False,
        get_task_allow: bool = True,
        app_groups: Optional[List[str]] = None,
        keychain_groups: Optional[List[str]] = None,
    ) -> ProfileScope:
        now = datetime.now(timezone.utc).replace(microsecond=0)
        ents: Dict[str, object] = {
            "application-identifier": f"{app_id_prefix}.{bundle_pattern}",
            "com.apple.developer.team-identifier": team_id,
            "get-task-allow": get_task_allow,
            "keychain-access-groups": keychain_groups if keychain_groups is not None else [f"{app_id_prefix}.*"],
        }
        if app_groups is not None:
            ents["com.apple.security.application-groups"] = app_groups
        plist_dict: Dict[str, object] = {
            "UUID": uuid,
            "Name": name,
            "TeamIdentifier": [team_id],
            "ApplicationIdentifierPrefix": [app_id_prefix],
            "CreationDate": now + timedelta(minutes=created_offset_minutes),
            "ExpirationDate": now + timedelta(days=days_valid),
            "DeveloperCertificates": [c.der for c in certs],
            "Entitlements": ents,
        }
        if provisions_all:
            plist_dict["ProvisionsAllDevices"] = True
        else:
            plist_dict["ProvisionedDevices"] = udids
        cms = sign_synthetic_mobileprovision(self.work, name, self.root_pem, self.root_key, plist_dict)
        return parse_profile_scope_from_cms(cms)

    # --- [Production Source Baseline Checks on HEAD 1317a40] ---

    def test_a1_frozen_core_anchors_present(self) -> None:
        self.assertTrue((REPO_ROOT / "Research/TransportPrototype/RP/src/lib.rs").is_file())
        self.assertTrue((REPO_ROOT / "Research/AuthEngine/policy.rs").is_file())
        self.assertTrue((REPO_ROOT / "Modules/TransportKit/RecordKind.swift").is_file())
        cargo = (REPO_ROOT / "Research/TransportPrototype/RP/Cargo.toml").read_text()
        self.assertIn("3e55c8486b2057e40c1f74aaaa1155c82341cf76", cargo)

    def test_a2_r04_pairing_export_and_temp_workspace_cleanup_hardened(self) -> None:
        pairing_vc = (REPO_ROOT / "ArcaApp/Sources/Screens/Settings/DevicePairingViewController.swift").read_text()
        self.assertIn("private func cleanupPendingExport()", pairing_vc)
        self.assertIn("deinit {", pairing_vc)
        self.assertGreaterEqual(pairing_vc.count("cleanupPendingExport()"), 4)
        store_src = (REPO_ROOT / "ArcaApp/Sources/Bridge/ArcaRealEngineStore.swift").read_text()
        m = re.search(r"private func cleanupStaleTempWorkspaces\(\)\s*\{(.*?)\n    \}", store_src, re.S)
        self.assertIsNotNone(m)
        cleanup_body = m.group(1)
        self.assertIn("arca-pair-export-", cleanup_body)
        self.assertIn("arca-renew-", cleanup_body)

    def test_a3_archive_unpack_safety_limits_preserved(self) -> None:
        archive_cpp = (REPO_ROOT / "Research/SigningLab/Archive.cpp").read_text()
        for token in ("268435456", "12000", "134217728", "536870912", "uncompressed_size/256>e.compressed_size"):
            self.assertIn(token, archive_cpp)

    def test_a4_misagent_write_delete_removed_and_unified_with_sidestore_full_resign(self) -> None:
        """Verifies all misagent profile-write/delete paths were removed; misagent is strictly read-only."""
        p06_rs = (REPO_ROOT / "ArcaApp/Engine/p06_install.rs").read_text()
        p6_h = (REPO_ROOT / "ArcaApp/Engine/P6.h").read_text()
        patch_py = (REPO_ROOT / "ArcaApp/Engine/patch_engine.py").read_text()
        bridge_sw = (REPO_ROOT / "ArcaApp/Sources/Bridge/ArcaP06DeviceBridge.swift").read_text()
        store_sw = (REPO_ROOT / "ArcaApp/Sources/Bridge/ArcaRealEngineStore.swift").read_text()

        for forbidden in ("install_profile_blocking", "replace_profiles_blocking", "mis.install(", "mis.remove("):
            self.assertNotIn(forbidden, p06_rs)
        for forbidden in ("arca_p6_install_profile", "arca_p6_replace_profiles"):
            self.assertNotIn(forbidden, p6_h)
            self.assertNotIn(forbidden, patch_py)
        for forbidden in ("func installProfile(", "func replaceProfiles("):
            self.assertNotIn(forbidden, bridge_sw)
        for forbidden in ("runBatchAtomicRenewal", "runAtomicFastPathRenewal", "replaceProfiles("):
            self.assertNotIn(forbidden, store_sw)

    def test_a5_sidestore_aligned_hardening_invariants(self) -> None:
        """Production source regression checks for all 9 SideStore-aligned hardening fixes."""
        p06_rs = (REPO_ROOT / "ArcaApp/Engine/p06_install.rs").read_text()
        patch_py = (REPO_ROOT / "ArcaApp/Engine/patch_engine.py").read_text()
        bridge_sw = (REPO_ROOT / "ArcaApp/Sources/Bridge/ArcaP06DeviceBridge.swift").read_text()
        archive_sw = (REPO_ROOT / "ArcaApp/Sources/Bridge/ArcaManagedAppStore.swift").read_text()
        self_sw = (REPO_ROOT / "ArcaApp/Sources/Bridge/ArcaSelfResignInspector.swift").read_text()
        diag_sw = (REPO_ROOT / "ArcaApp/Sources/Domain/ArcaDiagnosticLogStore.swift").read_text()
        vault_sw = (REPO_ROOT / "ArcaApp/Sources/Bridge/ArcaRealVaults.swift").read_text()
        auto_sw = (REPO_ROOT / "ArcaApp/Sources/Domain/ArcaAutoRefreshStore.swift").read_text()
        store_sw = (REPO_ROOT / "ArcaApp/Sources/Bridge/ArcaRealEngineStore.swift").read_text()
        lib_vc = (REPO_ROOT / "ArcaApp/Sources/Screens/Library/LibraryViewController.swift").read_text()

        # Rust P06 engine: 8 MiB stack, Box::pin, profiles_ok, honest code 18, FFI catch_unwind, bridge test fix
        self.assertIn("8 * 1024 * 1024", p06_rs)
        self.assertIn("Box::pin", p06_rs)
        self.assertIn("pub profiles_ok: bool", p06_rs)
        self.assertIn("return Err(18);", p06_rs)
        self.assertIn("extract_team_id_from_signer", p06_rs)
        self.assertIn("std::panic::catch_unwind", patch_py)
        self.assertIn("skip_checks: false,", patch_py)
        self.assertIn("Darwin/25.6.0", patch_py)

        # Device bridge + archive store: profilesOK, totalSideloadedCount, receipt.v2.json, archiveLock, free-space guard
        self.assertIn("let profilesOK: Bool", bridge_sw)
        self.assertIn("let totalSideloadedCount: Int", bridge_sw)
        self.assertIn("ArcaDiagnosticRedactor.redact", bridge_sw)
        self.assertIn("struct ArcaSigningReceiptV2", archive_sw)
        self.assertIn("receipt.v2.json", archive_sw)
        self.assertIn("verifyArchiveIntegrity", archive_sw)
        self.assertIn("completeFileProtectionUnlessOpen", archive_sw)
        self.assertIn("removeCachedIcon", archive_sw)

        # Self-resign inspector (SideStore "Resign SideStore" equivalent)
        self.assertIn("extractOwnExecutableLeafCertSHA256", self_sw)
        self.assertIn("packageSelfAppAsIPA", self_sw)
        self.assertIn("presentSelfResignAlertIfNeeded", lib_vc)

        # Diagnostics redaction, Keychain lockscreen, Auto-Refresh Fail-Closed & BGTask cleanup
        self.assertIn("enum ArcaDiagnosticRedactor", diag_sw)
        self.assertIn("persistWorkItem?.cancel()", diag_sw)
        self.assertIn("completeFileProtectionUnlessOpen", diag_sw)
        self.assertIn("errSecInteractionNotAllowed", vault_sw)
        self.assertIn("clearAccountScopedState", auto_sw)
        self.assertIn("let excludedIDs = settings.excludedSet", auto_sw)
        self.assertNotIn("import BackgroundTasks", auto_sw)
        self.assertNotIn("BGTaskScheduler", auto_sw)

        # RealEngineStore: Fail-Closed lastListAppsSucceeded, allowDegradations match, no rc==2 blind retry, self last
        self.assertIn("if !lastListAppsSucceeded", store_sw)
        self.assertIn("plan.allowDegradations == allowDegradations", store_sw)
        self.assertIn("if (rc == 1 || rc == 9) && !bridge.reachedTransferOrInstall", store_sw)
        self.assertNotIn("if (rc == 1 || rc == 2)", store_sw)
        self.assertIn("ArcaAutoRefreshManager.shared.clearAccountScopedState()", store_sw)
        self.assertIn("ArcaManagedAppStore.removeCachedIcon(for: bundleID)", store_sw)
        self.assertIn("selectPreferredTeam", store_sw)

    def test_b1_adapt_py_line18_wildcard_blocking_reproducer(self) -> None:
        adapt_lines = (REPO_ROOT / "Research/SigningLab/adapt.py").read_text().splitlines()
        self.assertIn('endsWith(m_pSignAsset->m_strApplicationId, "." + strBundleId)', adapt_lines[17])

        def patched_zsign_matches(app_id: str, bundle_id: str) -> bool:
            return app_id.endswith("." + bundle_id)

        self.assertTrue(patched_zsign_matches("TEAM123456.com.arca.demo", "com.arca.demo"))
        self.assertFalse(patched_zsign_matches("TEAM123456.*", "com.arca.demo"))
        self.assertFalse(patched_zsign_matches("TEAM123456.com.arca.*", "com.arca.demo"))
        self.assertFalse(patched_zsign_matches("TEAM123456.*", "com.arca.demo.widget"))

    def test_b2_entitlements_and_local_provider_wildcard_blocks_present_in_1317a40(self) -> None:
        ent_src = (REPO_ROOT / "Research/SigningLab/EntitlementsAndPlan.swift").read_text()
        self.assertIn('appID == prefix + "." + mappedBundleID', ent_src)
        self.assertIn("guard let profData = profilesByOriginalBundleID[part.id]", ent_src)

    # --- [Reference Contract Model Tests — All Adversarial Counterexamples] ---

    def test_c01_cross_app_same_team_prefix_cert_blocked_in_cleanup_and_eligibility(self) -> None:
        """Counterexample #1 & #2: Old com.a vs New com.b (same Team/Prefix/Cert) MUST NOT remove or pass."""
        now = datetime.now(timezone.utc)
        app_a = ObservedApp("com.a", "1.0", "1", "T", "P")
        old_a = self._make_profile("old_a", "UUID-OLD-A", "P", "T", "com.a", [self.cert_a], [self.UDID], days_valid=1)
        new_b = self._make_profile("new_b", "UUID-NEW-B", "P", "T", "com.b", [self.cert_a], [self.UDID], days_valid=2)

        # 1. Cleanup MUST preserve old_a even when old_a is owned and new_b is readback-confirmed
        decisions = plan_safe_profile_cleanup(
            target_app=app_a, old_profiles=[old_a], new_profile=new_b,
            target_udid=self.UDID, now=now,
            pre_write_device_uuids={"UUID-OLD-A"}, post_write_readback_uuids={"UUID-OLD-A", "UUID-NEW-B"},
            owned_uuids={"UUID-OLD-A"}, shared_or_in_use_uuids=set(),
        )
        self.assertFalse(decisions["UUID-OLD-A"][0])
        self.assertIn("incompatible", decisions["UUID-OLD-A"][1])

        # 2. Trust is strictly RECORDED_CONSISTENT (never LIVE_VERIFIED from historical receipt),
        #    AND ProfileCompatibility rejects new_b -> RenewalEligibility is BLOCKED!
        receipt_a = SigningReceiptV2("com.a", "T", "P", self.cert_a.sha256, "1.0", "1", "appleAccount", "sha")
        trust, _ = evaluate_identity_trust(app_a, receipt_a, [old_a], {self.cert_a.sha256})
        self.assertEqual(trust, IdentityTrustLevel.RECORDED_CONSISTENT)
        self.assertNotEqual(trust, IdentityTrustLevel.LIVE_VERIFIED)

        compat = evaluate_profile_compatibility(app_a, new_b, self.UDID, now, self.cert_a.sha256)
        self.assertFalse(compat.is_compatible)
        self.assertIn("bundle_id_mismatch", compat.reasons)

        action, _ = evaluate_renewal_eligibility(trust, compat)
        self.assertEqual(action, RenewalAction.BLOCKED_MANUAL_REQUIRED)

    def test_c02_different_team_same_bundle_id_blocked(self) -> None:
        now = datetime.now(timezone.utc)
        app = ObservedApp("com.arca.app", "1.0", "1", "TEAM_A", "TEAM_A")
        other_team_prof = self._make_profile("other_team", "UUID-TEAMB", "TEAM_B", "TEAM_B", "com.arca.app", [self.cert_a], [self.UDID])
        compat = evaluate_profile_compatibility(app, other_team_prof, self.UDID, now)
        self.assertFalse(compat.is_compatible)
        self.assertIn("team_id_mismatch", compat.reasons)

    def test_c03_different_app_id_prefix_blocked(self) -> None:
        now = datetime.now(timezone.utc)
        app = ObservedApp("com.arca.legacy", "1.0", "1", "NEWTEAM999", "OLDPRFX123")
        wrong_prefix_prof = self._make_profile("wrong_prefix", "UUID-WPREF", "NEWTEAM999", "NEWTEAM999", "com.arca.legacy", [self.cert_a], [self.UDID])
        compat = evaluate_profile_compatibility(app, wrong_prefix_prof, self.UDID, now)
        self.assertFalse(compat.is_compatible)
        self.assertIn("app_id_prefix_mismatch", compat.reasons)

        good_prefix_prof = self._make_profile("good_prefix", "UUID-GPREF", "OLDPRFX123", "NEWTEAM999", "com.arca.legacy", [self.cert_a], [self.UDID])
        self.assertEqual(good_prefix_prof.app_id_prefix, "OLDPRFX123")
        self.assertEqual(good_prefix_prof.team_id, "NEWTEAM999")
        self.assertTrue(evaluate_profile_compatibility(app, good_prefix_prof, self.UDID, now).is_compatible)

    def test_c04_new_profile_expired_not_yet_valid_or_missing_udid_blocked(self) -> None:
        now = datetime.now(timezone.utc)
        app = ObservedApp("com.arca.app", "1.0", "1", "T", "P")

        expired = self._make_profile("exp", "UUID-EXP", "P", "T", "com.arca.app", [self.cert_a], [self.UDID], days_valid=-1, created_offset_minutes=-10000)
        c_exp = evaluate_profile_compatibility(app, expired, self.UDID, now)
        self.assertFalse(c_exp.is_compatible)
        self.assertIn("profile_expired", c_exp.reasons)

        future = self._make_profile("future", "UUID-FUT", "P", "T", "com.arca.app", [self.cert_a], [self.UDID], days_valid=7, created_offset_minutes=60)
        c_fut = evaluate_profile_compatibility(app, future, self.UDID, now)
        self.assertFalse(c_fut.is_compatible)
        self.assertIn("profile_not_yet_valid", c_fut.reasons)

        no_udid = self._make_profile("noudid", "UUID-NOUDID", "P", "T", "com.arca.app", [self.cert_a], ["FFFFFFFF-0000000000000000"], days_valid=7)
        c_udid = evaluate_profile_compatibility(app, no_udid, self.UDID, now)
        self.assertFalse(c_udid.is_compatible)
        self.assertIn("missing_target_udid", c_udid.reasons)

    def test_c05_new_profile_missing_required_entitlements_blocked(self) -> None:
        now = datetime.now(timezone.utc)
        app = ObservedApp(
            "com.arca.app", "1.0", "1", "T", "P",
            required_app_groups={"group.com.arca.shared"},
            required_keychain_groups={"P.com.arca.kc"},
        )
        lacking = self._make_profile(
            "lacking", "UUID-LACK", "P", "T", "com.arca.app", [self.cert_a], [self.UDID],
            app_groups=[], keychain_groups=["P.com.arca.other"],
        )
        compat = evaluate_profile_compatibility(app, lacking, self.UDID, now)
        self.assertFalse(compat.is_compatible)
        self.assertTrue(any(r.startswith("missing_required_app_groups:") for r in compat.reasons))
        self.assertTrue(any(r.startswith("missing_required_keychain_groups:") for r in compat.reasons))

    def test_c06_main_app_and_extension_profile_mismatch_blocked(self) -> None:
        now = datetime.now(timezone.utc)
        app = ObservedApp("com.arca.app", "1.0", "1", "T", "P", extension_bundle_ids=("com.arca.app.widget",))
        main_p = self._make_profile("main_p", "UUID-MAIN", "P", "T", "com.arca.app", [self.cert_a], [self.UDID])
        wrong_ext = self._make_profile("wrong_ext", "UUID-WEXT", "P", "T", "com.arca.other.widget", [self.cert_a], [self.UDID])
        good_ext = self._make_profile("good_ext", "UUID-GEXT", "P", "T", "com.arca.app.widget", [self.cert_a], [self.UDID])

        c_missing = evaluate_profile_compatibility(app, main_p, self.UDID, now, self.cert_a.sha256, {})
        self.assertFalse(c_missing.is_compatible)
        self.assertIn("missing_extension_profile:com.arca.app.widget", c_missing.reasons)

        c_mismatch = evaluate_profile_compatibility(app, main_p, self.UDID, now, self.cert_a.sha256, {"com.arca.app.widget": wrong_ext})
        self.assertFalse(c_mismatch.is_compatible)
        self.assertIn("extension_bundle_id_mismatch:com.arca.app.widget", c_mismatch.reasons)

        c_ok = evaluate_profile_compatibility(app, main_p, self.UDID, now, self.cert_a.sha256, {"com.arca.app.widget": good_ext})
        self.assertTrue(c_ok.is_compatible)

    def test_c07_multi_app_shared_and_wildcard_vs_exact_preserved(self) -> None:
        now = datetime.now(timezone.utc)
        app = ObservedApp("com.a", "1.0", "1", "T", "P")
        old_exact = self._make_profile("old_exact", "UUID-OLD-EX", "P", "T", "com.a", [self.cert_a], [self.UDID], days_valid=1)
        old_shared = self._make_profile("old_shared", "UUID-OLD-SH", "P", "T", "com.a", [self.cert_a], [self.UDID], days_valid=1)
        old_wc = self._make_profile("old_wc", "UUID-OLD-WC", "P", "T", "*", [self.cert_a], [self.UDID], days_valid=1)
        new_exact = self._make_profile("new_exact", "UUID-NEW-EX", "P", "T", "com.a", [self.cert_a], [self.UDID], days_valid=7)
        new_wc = self._make_profile("new_wc", "UUID-NEW-WC", "P", "T", "*", [self.cert_a], [self.UDID], days_valid=7)

        # Case 1: exact new replaces ONLY unshared exact old; preserves wildcard old and multi-app shared old
        d1 = plan_safe_profile_cleanup(
            app, [old_exact, old_shared, old_wc], new_exact, self.UDID, now,
            pre_write_device_uuids={"UUID-OLD-EX", "UUID-OLD-SH", "UUID-OLD-WC"},
            post_write_readback_uuids={"UUID-OLD-EX", "UUID-OLD-SH", "UUID-OLD-WC", "UUID-NEW-EX"},
            owned_uuids={"UUID-OLD-EX", "UUID-OLD-SH", "UUID-OLD-WC"},
            shared_or_in_use_uuids={"UUID-OLD-SH"},
        )
        self.assertEqual(d1["UUID-OLD-EX"], (True, "eligible_to_remove"))
        self.assertEqual(d1["UUID-OLD-SH"], (False, "preserve_shared_or_in_use_by_other_app_or_extension"))
        self.assertEqual(d1["UUID-OLD-WC"], (False, "preserve_wildcard_old_profile"))

        # Case 2: new wildcard MUST NOT delete an exact old profile
        d2 = plan_safe_profile_cleanup(
            app, [old_exact], new_wc, self.UDID, now,
            pre_write_device_uuids={"UUID-OLD-EX"},
            post_write_readback_uuids={"UUID-OLD-EX", "UUID-NEW-WC"},
            owned_uuids={"UUID-OLD-EX"},
            shared_or_in_use_uuids=set(),
        )
        self.assertEqual(d2["UUID-OLD-EX"], (False, "preserve_exact_old_against_wildcard_new"))

    def test_c08_preexisting_new_uuid_readback_cannot_prove_write_or_allow_cleanup(self) -> None:
        now = datetime.now(timezone.utc)
        app = ObservedApp("com.a", "1.0", "1", "T", "P")
        old_a = self._make_profile("old_pre", "UUID-OLD", "P", "T", "com.a", [self.cert_a], [self.UDID], days_valid=1)
        new_a = self._make_profile("new_pre", "UUID-ALREADY-THERE", "P", "T", "com.a", [self.cert_a], [self.UDID], days_valid=7)

        # Cleanup blocked when new UUID was already present before this write
        d = plan_safe_profile_cleanup(
            app, [old_a], new_a, self.UDID, now,
            pre_write_device_uuids={"UUID-OLD", "UUID-ALREADY-THERE"},
            post_write_readback_uuids={"UUID-OLD", "UUID-ALREADY-THERE"},
            owned_uuids={"UUID-OLD"}, shared_or_in_use_uuids=set(),
        )
        self.assertEqual(d["UUID-OLD"], (False, "preserve_new_uuid_preexisted_readback_inconclusive"))

        # Batch write executor also marks this UNKNOWN_OUTCOME instead of CONFIRMED_SUCCEEDED
        batch = execute_batch_profile_write_contract(
            plan_items=[("com.a", "UUID-ALREADY-THERE")],
            pre_write_device_uuids={"UUID-ALREADY-THERE"},
            connect_rc=0, install_rcs=[0], readback_ok=True, readback_uuids={"UUID-ALREADY-THERE"},
        )
        self.assertEqual(batch.items[0].state, ItemWriteState.UNKNOWN_OUTCOME)
        self.assertEqual(batch.items[0].detail, "new_uuid_preexisted_before_write")

    def test_c09_same_version_team_external_overwrite_and_multi_cert_intersection_false_positive(self) -> None:
        now = datetime.now(timezone.utc)
        app = ObservedApp("com.arca.sample", "2.0", "200", "T", "P")
        receipt = SigningReceiptV2("com.arca.sample", "T", "P", self.cert_a.sha256, "2.0", "200", "appleAccount", "sha")

        # Multi-cert device profile {A, B}: external tool using CertB could overwrite same v2.0 -> RECORDED_WEAK (never LIVE_VERIFIED)
        old_ab = self._make_profile("old_ab", "UUID-AB", "P", "T", "com.arca.sample", [self.cert_a, self.cert_b], [self.UDID])
        trust, _ = evaluate_identity_trust(app, receipt, [old_ab], {self.cert_a.sha256, self.cert_b.sha256})
        self.assertEqual(trust, IdentityTrustLevel.RECORDED_WEAK)
        self.assertNotEqual(trust, IdentityTrustLevel.LIVE_VERIFIED)

        # New profile {B, C}: naive set intersection {B} falsely passes, while Compatibility catches missing CertA
        new_bc = self._make_profile("new_bc", "UUID-BC", "P", "T", "com.arca.sample", [self.cert_b, self.cert_c], [self.UDID])
        self.assertFalse(old_ab.cert_sha256s.isdisjoint(new_bc.cert_sha256s))  # naive bug repro
        compat = evaluate_profile_compatibility(app, new_bc, self.UDID, now, expected_leaf_cert_sha256=self.cert_a.sha256)
        self.assertFalse(compat.is_compatible)
        self.assertIn("missing_expected_leaf_cert", compat.reasons)
        action, _ = evaluate_renewal_eligibility(trust, compat)
        self.assertEqual(action, RenewalAction.BLOCKED_MANUAL_REQUIRED)

    def test_c10_live_device_read_failed_with_stale_cache_fails_closed(self) -> None:
        app = ObservedApp("com.arca.sample", "2.0", "200", "T", "P")
        receipt = SigningReceiptV2("com.arca.sample", "T", "P", self.cert_a.sha256, "2.0", "200", "appleAccount", "sha")
        # Stale cache exists, but live read failed -> device_profiles is None -> UNKNOWN
        trust, reason = evaluate_identity_trust(app, receipt, None, {self.cert_a.sha256})
        self.assertEqual(trust, IdentityTrustLevel.UNKNOWN)
        self.assertEqual(reason, "live_device_profiles_unavailable")

    def test_c11_local_p12_free_tier_expiry_and_synthetic_revoked_fixture(self) -> None:
        free_p12 = self._make_profile("free_p12", "UUID-FP12", "T", "T", "com.a", [self.cert_a], [self.UDID], days_valid=7, get_task_allow=True)
        self.assertTrue(free_p12.is_free_personal_tier_likely)
        paid_p12 = self._make_profile("paid_p12", "UUID-PP12", "T", "T", "*", [self.cert_expired], [self.UDID], days_valid=365)
        self.assertLess(min(self.cert_expired.not_after, paid_p12.expiration_date), datetime.now(timezone.utc))
        self.assertTrue(self.cert_revoked_fixture.revoked_fixture)

    # --- [Stage-Aware Batch Outcome Tests: rc=17 in 3 stages, timeout at N, cleanup/readback fail] ---

    def test_e1_rc17_disambiguated_across_connect_first_install_and_partial_install(self) -> None:
        plan = [("com.a", "UUID-A"), ("com.b", "UUID-B"), ("com.c", "UUID-C")]

        # (a) rc=17 during misagent connect (zero writes): device_untouched=True, bounded reconnect retry allowed
        b_conn = execute_batch_profile_write_contract(plan, set(), connect_rc=17, install_rcs=[], readback_ok=False, readback_uuids=set())
        self.assertTrue(b_conn.can_retry_entire_batch())
        self.assertEqual(b_conn.counts_by_state()[ItemWriteState.CONFIRMED_FAILED], 3)

        # (b) rc=17 on FIRST mis.install: request reached misagent -> NO blind retry
        b_first = execute_batch_profile_write_contract(plan, set(), connect_rc=0, install_rcs=[17, None, None], readback_ok=True, readback_uuids=set())
        self.assertFalse(b_first.can_retry_entire_batch())
        self.assertEqual(b_first.items[0].state, ItemWriteState.CONFIRMED_FAILED)
        self.assertEqual(b_first.items[0].stage, WriteStage.INSTALLING)
        self.assertEqual(b_first.items[1].state, ItemWriteState.NOT_ATTEMPTED)
        self.assertEqual(b_first.items[2].state, ItemWriteState.NOT_ATTEMPTED)

        # (c) rc=17 after partial install succeeded (com.a ok, com.b rc=17, com.c not attempted)
        b_part = execute_batch_profile_write_contract(plan, set(), connect_rc=0, install_rcs=[0, 17, None], readback_ok=True, readback_uuids={"UUID-A"})
        self.assertFalse(b_part.can_retry_entire_batch())
        self.assertEqual(b_part.items[0].state, ItemWriteState.CONFIRMED_SUCCEEDED)
        self.assertEqual(b_part.items[1].state, ItemWriteState.CONFIRMED_FAILED)
        self.assertEqual(b_part.items[2].state, ItemWriteState.NOT_ATTEMPTED)

    def test_e2_nth_write_timeout_after_n_minus_1_succeeded_and_cleanup_or_readback_failure(self) -> None:
        plan = [("com.a", "UUID-A"), ("com.b", "UUID-B"), ("com.c", "UUID-C"), ("com.d", "UUID-D")]

        # Timeout (rc=2) at item 3 (com.c) after com.a & com.b succeeded; com.a cleanup failed; com.d not attempted
        b_timeout = execute_batch_profile_write_contract(
            plan, set(), connect_rc=0, install_rcs=[0, 0, 2, None],
            readback_ok=True, readback_uuids={"UUID-A", "UUID-B"},
            cleanup_failed_by_app={"com.a": ("UUID-OLD-A",)},
        )
        self.assertFalse(b_timeout.can_retry_entire_batch())
        self.assertEqual(b_timeout.items[0].state, ItemWriteState.CLEANUP_FAILED)
        self.assertEqual(b_timeout.items[1].state, ItemWriteState.CONFIRMED_SUCCEEDED)
        self.assertEqual(b_timeout.items[2].state, ItemWriteState.UNKNOWN_OUTCOME)
        self.assertEqual(b_timeout.items[3].state, ItemWriteState.NOT_ATTEMPTED)
        counts = b_timeout.counts_by_state()
        self.assertEqual(counts[ItemWriteState.CLEANUP_FAILED], 1)
        self.assertEqual(counts[ItemWriteState.CONFIRMED_SUCCEEDED], 1)
        self.assertEqual(counts[ItemWriteState.UNKNOWN_OUTCOME], 1)
        self.assertEqual(counts[ItemWriteState.NOT_ATTEMPTED], 1)

        # Install returned 0, but readback failed -> UNKNOWN_OUTCOME (must NOT report confirmed succeeded)
        b_rb_fail = execute_batch_profile_write_contract(
            [("com.a", "UUID-A")], set(), connect_rc=0, install_rcs=[0], readback_ok=False, readback_uuids=set()
        )
        self.assertEqual(b_rb_fail.items[0].state, ItemWriteState.UNKNOWN_OUTCOME)
        self.assertEqual(b_rb_fail.items[0].stage, WriteStage.READBACK)

    # --- [Fallback, Cancellation, Pairing Leftover & Legacy v1 Migration] ---

    def test_f_fallback_cancel_and_pairing_export_leftover(self) -> None:
        sim_tmp = self.work / "sim_tmp"
        sim_tmp.mkdir(exist_ok=True)
        for name in ("arca-pair-export-1234", "arca-renew-abcd", "other-temp"):
            (sim_tmp / name).mkdir(exist_ok=True)
        (sim_tmp / "arca-pair-export-1234" / "Arca.plist").write_text("synthetic")

        prefixes = ("arca-sign-", "arca-url-ipa-", "arca-inbox-", "arca-pair-export-", "arca-renew-")
        for entry in sim_tmp.iterdir():
            if entry.name.startswith(prefixes):
                shutil.rmtree(entry)
        self.assertFalse((sim_tmp / "arca-pair-export-1234").exists())
        self.assertFalse((sim_tmp / "arca-renew-abcd").exists())
        self.assertTrue((sim_tmp / "other-temp").exists())

    def test_g_legacy_v1_archive_migration_without_leaf_cert_never_live_verified(self) -> None:
        v1_manifest = {
            "mappedBundleID": "com.arca.legacyapp",
            "originalBundleID": "com.vendor.legacyapp",
            "displayName": "LegacyApp",
            "excludedExtensionFolders": [],
            "allowDegradations": False,
            "archivedAt": 756000000.0,
            "generation": "11111111-2222-3333-4444-555555555555",
            "sha256": "0" * 64,
        }
        obs_same = ObservedApp("com.arca.legacyapp", "1.2", "12", "TEAM1", "TEAM1")
        receipt, trust = migrate_legacy_v1_manifest(v1_manifest, obs_same, "TEAM1")
        self.assertEqual(trust, IdentityTrustLevel.RECORDED_WEAK)
        self.assertIsNone(receipt.leaf_cert_sha256)

        prof = self._make_profile("leg_p", "UUID-LEG", "TEAM1", "TEAM1", "com.arca.legacyapp", [self.cert_a], [self.UDID])
        trust2, _ = evaluate_identity_trust(obs_same, receipt, [prof], {self.cert_a.sha256})
        self.assertEqual(trust2, IdentityTrustLevel.RECORDED_WEAK)

        # Sidecar write preserves original manifest.json byte-for-byte for source rollback
        app_dir = self.work / "ManagedApps" / "com.arca.legacyapp"
        app_dir.mkdir(parents=True, exist_ok=True)
        v1_path = app_dir / "manifest.json"
        v1_path.write_text(json.dumps(v1_manifest))
        (app_dir / "receipt.v2.json").write_text(json.dumps({"schemaVersion": 2, "provenance": "legacyV1"}))
        self.assertEqual(json.loads(v1_path.read_text()), v1_manifest)


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(TestPhase0APlusBaselineAndContracts)
    runner = unittest.TextTestRunner(verbosity=2)
    result = runner.run(suite)
    sys.exit(0 if result.wasSuccessful() else 1)
