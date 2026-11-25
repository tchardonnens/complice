# The builder runs on the build machine's own architecture and cross-compiles for the target, so
# an Apple Silicon Mac can build the amd64 image (rustc crashes under qemu emulation).
FROM --platform=$BUILDPLATFORM rust:1-slim-trixie AS build
ARG TARGETARCH
RUN case "$TARGETARCH" in \
      amd64) echo x86_64-unknown-linux-gnu > /target; arch=x86-64 ;; \
      arm64) echo aarch64-unknown-linux-gnu > /target; arch=aarch64 ;; \
      *) echo "unsupported TARGETARCH $TARGETARCH" >&2; exit 1 ;; \
    esac \
 && apt-get update \
 && apt-get install -y --no-install-recommends cmake gcc-$arch-linux-gnu g++-$arch-linux-gnu libc6-dev-$TARGETARCH-cross \
 && rm -rf /var/lib/apt/lists/* \
 && rustup target add "$(cat /target)"
# Cross linker and C compilers (aws-lc-sys and ring compile C); harmless when building natively.
ENV CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=x86_64-linux-gnu-gcc \
    CC_x86_64_unknown_linux_gnu=x86_64-linux-gnu-gcc \
    CXX_x86_64_unknown_linux_gnu=x86_64-linux-gnu-g++ \
    AR_x86_64_unknown_linux_gnu=x86_64-linux-gnu-ar \
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc \
    CC_aarch64_unknown_linux_gnu=aarch64-linux-gnu-gcc \
    CXX_aarch64_unknown_linux_gnu=aarch64-linux-gnu-g++ \
    AR_aarch64_unknown_linux_gnu=aarch64-linux-gnu-ar
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src src
RUN cargo build --release --locked --target "$(cat /target)" \
 && cp "target/$(cat /target)/release/complice-server" /complice-server

FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=build /complice-server /usr/local/bin/complice-server
USER nobody
EXPOSE 8080
CMD ["complice-server"]
