# A Linux container for running the test suite, as a second layer of isolation
# on top of the one each test sets up for itself. Built and run by
# test/run-in-docker. It can't test the macOS code paths. UBUNTU_VERSION picks
# the release: 26.04 is where coreutils is the Rust rewrite. TMUX_VERSION picks
# the tmux: left empty, the image has the release's own, and set to a version
# such as 3.8, it builds that tmux from its release on GitHub.
ARG UBUNTU_VERSION=24.04
FROM ubuntu:${UBUNTU_VERSION}

ARG TMUX_VERSION=
RUN if [ -z "$TMUX_VERSION" ]; then packages=tmux; \
    else packages="curl build-essential pkg-config bison libevent-dev libncurses-dev"; fi \
 && apt-get update \
 && apt-get install -y --no-install-recommends python3 git ca-certificates procps util-linux strace $packages \
 && rm -rf /var/lib/apt/lists/*

# The release's tarball is checked against the SHA-256 digest that GitHub's
# release API reports for it, written here for each version the image can
# build. The build fails for a version with no digest here, for a tarball
# whose digest differs, and for a tmux that reports another version.
RUN set -eu; \
    [ -n "$TMUX_VERSION" ] || exit 0; \
    case "$TMUX_VERSION" in \
      3.6b) sha256=390759d25fdba016887ec982b808927e637070fd7d03a8021f8ef3102b9ae3c7 ;; \
      3.7) sha256=2344f191501b8a73eb71dd6c5fd5dcf8c765f5066f34ab46f04b3013dc7bc1a5 ;; \
      3.8) sha256=e79c699c7e949dccd0a4a125e17b8d1261e311b16979dbc8eb34542f3966d82e ;; \
      *) echo "test/Dockerfile has no SHA-256 digest for tmux $TMUX_VERSION" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --connect-timeout 30 --retry 3 -o /tmp/tmux.tar.gz \
      "https://github.com/tmux/tmux/releases/download/$TMUX_VERSION/tmux-$TMUX_VERSION.tar.gz"; \
    echo "$sha256  /tmp/tmux.tar.gz" | sha256sum -c -; \
    mkdir /tmp/tmux; \
    tar -xzf /tmp/tmux.tar.gz -C /tmp/tmux --strip-components 1; \
    cd /tmp/tmux; \
    ./configure --prefix=/usr >/dev/null; \
    make -j"$(nproc)" >/dev/null; \
    make install >/dev/null; \
    cd /; \
    rm -rf /tmp/tmux /tmp/tmux.tar.gz; \
    [ "$(tmux -V)" = "tmux $TMUX_VERSION" ]

# bats-core v1.14.0, checked out by its commit, because a tag can be moved.
ARG BATS_COMMIT=eb7f42f8d608ac693d7a4b67474f6714ea68cfc5
RUN git init -q /tmp/bats \
 && git -C /tmp/bats fetch -q --depth 1 https://github.com/bats-core/bats-core.git "$BATS_COMMIT" \
 && git -C /tmp/bats checkout -q FETCH_HEAD \
 && /tmp/bats/install.sh /usr/local \
 && rm -rf /tmp/bats

RUN useradd --create-home tester
USER tester
WORKDIR /src
ENTRYPOINT ["bats", "--print-output-on-failure"]
CMD ["test/"]
