# A Linux container for running the test suite, as a second layer of isolation
# on top of the one each test sets up for itself. Built and run by
# test/run-in-docker. It can't test the macOS code paths. UBUNTU_VERSION picks
# the release: 26.04 is where coreutils is the Rust rewrite.
ARG UBUNTU_VERSION=24.04
FROM ubuntu:${UBUNTU_VERSION}

RUN apt-get update \
 && apt-get install -y --no-install-recommends tmux python3 git ca-certificates procps util-linux \
 && rm -rf /var/lib/apt/lists/*

ARG BATS_VERSION=v1.14.0
RUN git clone --depth 1 --branch "$BATS_VERSION" https://github.com/bats-core/bats-core.git /tmp/bats \
 && /tmp/bats/install.sh /usr/local \
 && rm -rf /tmp/bats

RUN useradd --create-home tester
USER tester
WORKDIR /src
ENTRYPOINT ["bats", "--print-output-on-failure"]
CMD ["test/"]
