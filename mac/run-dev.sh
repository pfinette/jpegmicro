#!/bin/zsh
# Runs the app with a dev build of the engine.
#   JPEGMICRO_DRY_RUN=1 ./run-dev.sh    analyze only, touch nothing
#   JPEGMICRO_OPEN=/a:/b                 process those paths at launch
set -e
ROOT=${0:A:h:h}
(cd $ROOT && cargo build --release -q --bin jpegmicro-cli)
export JPEGMICRO_CLI=$ROOT/target/release/jpegmicro-cli
cd ${0:A:h} && swift build && exec .build/debug/JPEGmicro
