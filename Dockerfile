ARG BUILDPLATFORM
FROM --platform=$BUILDPLATFORM docker.io/library/alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS build
ARG BUILDARCH
RUN set -eu; \
    case "$BUILDARCH" in \
        amd64) arch=x86_64; sha256=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a ;; \
        arm64) arch=aarch64; sha256=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795 ;; \
        *) echo "Unsupported builder architecture: $BUILDARCH" >&2; exit 1 ;; \
    esac; \
    version=0.17.1; \
    archive="zig-$arch-linux-$version.tar.xz"; \
    apk add --no-cache ca-certificates curl; \
    curl -fsSL -o "/tmp/$archive" "https://ziglang.org/download/$version/$archive"; \
    printf '%s  %s\n' "$sha256" "/tmp/$archive" | sha256sum -c -; \
    mkdir -p /opt/zig; \
    tar -xJf "/tmp/$archive" -C /opt/zig --strip-components=1; \
    rm "/tmp/$archive"

WORKDIR /src
COPY build.zig build.zig.zon LICENSE ./
COPY src/ src/
COPY web/ web/
ARG TARGETOS
ARG TARGETARCH
RUN set -eu; \
    case "$TARGETOS/$TARGETARCH" in \
        linux/amd64) target=x86_64-linux-musl ;; \
        linux/arm64) target=aarch64-linux-musl ;; \
        *) echo "Unsupported target platform: $TARGETOS/$TARGETARCH" >&2; exit 1 ;; \
    esac; \
    /opt/zig/zig build -Dtarget="$target" -Doptimize=ReleaseSafe --prefix /rootfs/usr/local; \
    mkdir -p /rootfs/etc/ssl/certs; \
    cp /etc/ssl/certs/ca-certificates.crt /rootfs/etc/ssl/certs/; \
    cp LICENSE /rootfs/usr/local/share/licenses/zshare/LICENSE; \
    mkdir -m 0700 /rootfs/data; \
    chown 65532:65532 /rootfs/data

FROM scratch
COPY --from=build /rootfs/ /
ENV ZSHARE_LISTEN=0.0.0.0:8080 \
    ZSHARE_ALLOW_NON_LOOPBACK=1 \
    ZSHARE_DATA_DIR=/data
USER 65532:65532
EXPOSE 8080/tcp
ENTRYPOINT ["/usr/local/bin/zshare"]
CMD ["serve"]
