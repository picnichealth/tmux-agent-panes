# A Linux container for running the test suite, as a second layer of isolation
# on top of the one each test sets up for itself. Built and run by
# test/run-in-docker. It can't test the macOS code paths. UBUNTU_VERSION picks
# the release: 26.04 is where coreutils is the Rust rewrite.
ARG UBUNTU_VERSION=24.04
FROM ubuntu:${UBUNTU_VERSION}

RUN apt-get update \
 && apt-get install -y --no-install-recommends tmux python3 git ca-certificates procps util-linux \
 && rm -rf /var/lib/apt/lists/*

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
