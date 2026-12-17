#!/usr/bin/env bash
set -euo pipefail

readonly VERSION=5.5.49
readonly COMMIT=2e0df66a7805a1ccb7f4e27dcc6c36de215069b1
readonly UPSTREAM=https://gitlab.linphone.org/BC/public/linphone-sdk.git

if [[ $# -lt 1 || $# -gt 2 ]]; then
  printf 'Usage: %s <absolute-install-prefix> [absolute-work-directory]\n' "$0" >&2
  exit 2
fi
prefix=$1
work=${2:-"$HOME/.cache/linphone-sdk/$VERSION"}
if [[ $prefix != /* || $work != /* || $prefix == / || $work == / ]]; then
  printf 'Specify non-root absolute paths for the prefix and work directory.\n' >&2
  exit 2
fi
if [[ $(uname -s) != Linux ]]; then
  printf 'This helper is only for Linux.\n' >&2
  exit 2
fi
profile=${LINPHONE_SDK_PROFILE:-full}
case $profile in
  full) media_flags=(-DENABLE_VIDEO=ON -DENABLE_AV1=ON) ;;
  audio) media_flags=(-DENABLE_VIDEO=OFF -DENABLE_AV1=OFF) ;;
  *) printf 'LINPHONE_SDK_PROFILE must be full or audio.\n' >&2; exit 2 ;;
esac
for command in git cmake ninja; do
  if ! command -v "$command" >/dev/null; then
    printf 'Required build tool not found: %s\n' "$command" >&2
    exit 2
  fi
done
mkdir -p -- "$work"
source_dir="$work/source"
build_dir="$work/build-$profile"
if [[ ! -e $source_dir ]]; then
  git clone --branch "$VERSION" --depth 1 "$UPSTREAM" "$source_dir"
fi
if [[ ! -d $source_dir/.git ||
      $(git -C "$source_dir" remote get-url origin) != "$UPSTREAM" ||
      $(git -C "$source_dir" rev-parse HEAD) != "$COMMIT" ]]; then
  printf 'Expected the unmodified upstream %s checkout (%s) at %s.\n' \
    "$VERSION" "$COMMIT" "$source_dir" >&2
  exit 1
fi
if [[ -n $(git -C "$source_dir" status --porcelain --untracked-files=all) ]]; then
  printf 'SDK source is modified: %s\n' "$source_dir" >&2
  exit 1
fi
git -C "$source_dir" submodule update --init --recursive --jobs 4
cmake --preset=default -S "$source_dir" -B "$build_dir" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
  -DBUILD_SHARED_LIBS=ON -DENABLE_UNIT_TESTS=OFF -DENABLE_TESTS_COMPONENT=OFF \
  -DENABLE_DOC=OFF -DENABLE_JAVA_WRAPPER=OFF "${media_flags[@]}" \
  -DENABLE_GPL_THIRD_PARTIES=OFF -DENABLE_NON_FREE_FEATURES=OFF
cmake --build "$build_dir" --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-4}"
cmake --install "$build_dir"
printf 'Installed Liblinphone %s (%s). Export LINPHONE_SDK_ROOT=%q\n' \
  "$VERSION" "$profile" "$prefix"
