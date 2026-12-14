set -eu
lab=$(cd "$(dirname "$0")" && pwd)
z="$PWD/src"
python3 "$lab/adapt.py" "$z"
mkdir -p obj
cd obj
for file in ioapi zip unzip; do
  $CC $FLAGS -DMINIZIP_FOPEN_NO_64 -DNOUNCRYPT -DNOCRYPT -D_FILE_OFFSET_BITS=64 -c "$z/third-party/minizip/$file.c"
done
$CXX $FLAGS -std=c++17 -Wno-deprecated-declarations -I"$z" -I"$z/common" -I"$z/third-party/minizip" -c \
 "$z"/{archo,macho,signing,bundle,openssl}.cpp "$z"/common/{fs,json,log,sha,util,timer}.cpp "$lab"/Key.cpp "$lab"/Archive.cpp
ar rcs ../libsign.a *.o
