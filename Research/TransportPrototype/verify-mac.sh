#!/bin/sh
set -eu
cd "$(dirname "$0")"
xcodebuild -project TransportLab.xcodeproj -target TransportLab -configuration Debug \
  -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build
