#!/bin/bash
set -o pipefail
mode=$1
phase() { local n=$1 s=$SECONDS; shift; "$@" > "/tmp/$n.log" 2>&1; local c=$?; echo "PHASE $n $((SECONDS - s))s exit $c"; tail -4 "/tmp/$n.log"; }
if [[ $mode == test ]]; then
  build=(swift test --package-path Gateway --force-resolved-versions)
  phase core swift test --package-path Core
  phase build-only swift build --build-tests --package-path Gateway --force-resolved-versions
else
  build=(swift build --package-path Gateway --configuration release --static-swift-stdlib --force-resolved-versions --product LyktaGateway)
fi
nproc; swift --version 2>&1 | head -2
phase cold "${build[@]}"
phase noop "${build[@]}"
du -sh Gateway/.build Gateway/.build/* 2>/dev/null
apt-get install -y -q zstd > /dev/null 2>&1
s=$SECONDS; tar -cf - Gateway/.build | zstd -T0 -3 -q -o /tmp/build.tzst; ls -lh /tmp/build.tzst; echo "PHASE pack $((SECONDS - s))s"
rm -rf Gateway/.build; find Gateway Core -name '*.swift' -exec touch {} +
s=$SECONDS; zstd -dc /tmp/build.tzst | tar -xf -; echo "PHASE unpack $((SECONDS - s))s"
phase restored "${build[@]}"
grep -cE 'Compiling|SwiftCompile' /tmp/restored.log
file=$(ls -S Gateway/Sources/LyktaGateway/*.swift | head -1); printf '\nprivate let measuredChange = 41\n' >> "$file"
phase onefile "${build[@]}"
