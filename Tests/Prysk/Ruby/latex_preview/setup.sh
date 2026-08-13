#!/usr/bin/env sh

# -- Variables -----------------------------------------------------------------

export BUNDLE_DIRECTORY="`cd "${TESTDIR}/../../../../";pwd`";
export PATH=$PATH:${BUNDLE_DIRECTORY}/Support/bin/
export TEX_DIRECTORY="${BUNDLE_DIRECTORY}/Tests/TeX"
export GOLDEN_FRAGMENT="${BUNDLE_DIRECTORY}/Tests/Ruby/fixtures/showcase.html"
