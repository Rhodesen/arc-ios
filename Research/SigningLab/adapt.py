"""Apply private build-tree changes to the pinned MIT sources, never vendor upstream."""
from pathlib import Path
import sys
root=Path(sys.argv[1])
def edit(file,before,after):
    p=root/file
    s=p.read_text()
    assert s.count(before)==1,before
    p.write_text(s.replace(before,after))
edit('common/log.cpp','g_nLogLevel = ZLog::E_INFO','g_nLogLevel = ZLog::E_NONE')
edit('openssl.cpp','ERR_print_errors_fp(stdout);','ERR_clear_error();')
edit('openssl.cpp','BIO_new_file(strPKeyFile.c_str(), "rb")','BIO_new_mem_buf(strPKeyFile.data(), (int)strPKeyFile.size())')
edit('openssl.h','ZSignAsset();','ZSignAsset();\n\t~ZSignAsset();')
with (root/'openssl.cpp').open("a") as f:
    f.write('\nZSignAsset::~ZSignAsset(){ EVP_PKEY_free((EVP_PKEY*)m_evpPKey); X509_free((X509*)m_x509Cert); if(m_caCerts) sk_X509_pop_free((STACK_OF(X509)*)m_caCerts,X509_free); }\n')
edit('signing.cpp','#ifndef _WIN32\n\tif (ZFile::IsFileExists("/usr/bin/csreq"))','#if 0\n\tif (ZFile::IsFileExists("/usr/bin/csreq"))')
edit('bundle.cpp','if (m_pSignAssets) {\n\t\tauto endsWith','if (m_pSignAssets && (strFolder == "/" || ZFile::IsPathSuffix(strFolder, ".appex"))) {\n\t\tauto endsWith')
edit('bundle.cpp','if (endsWith(m_pSignAsset->m_strApplicationId, strBundleId))','if (endsWith(m_pSignAsset->m_strApplicationId, "." + strBundleId))')
