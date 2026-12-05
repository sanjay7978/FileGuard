# Shared helpers for FileGuard scripts. Sourced, not executed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# With only the Command Line Tools (no Xcode), Swift Testing's framework is installed but not on the
# default search path. Add it explicitly in that case only.
TEST_FLAGS=()
CLT_FW=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
CLT_LIB=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
if [[ "$(xcode-select -p 2>/dev/null)" == /Library/Developer/CommandLineTools* && -d "$CLT_FW/Testing.framework" ]]; then
  TEST_FLAGS=(-Xswiftc -F -Xswiftc "$CLT_FW" -Xlinker -F -Xlinker "$CLT_FW"
              -Xlinker -rpath -Xlinker "$CLT_FW" -Xlinker -rpath -Xlinker "$CLT_LIB")
fi
