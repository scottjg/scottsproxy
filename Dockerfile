FROM alpine:latest

RUN apk add --no-cache \
    ca-certificates \
    squid \
    curl \
    wget

# Official static Tailscale binaries (multi-arch via TARGETARCH).
# TS_VERSION=latest pulls current stable via pkgs.tailscale.com redirect.
# Pin with e.g. --build-arg TS_VERSION=1.98.10 if you need a fixed release.
ARG TARGETARCH=amd64
ARG TS_VERSION=latest
RUN set -eux; \
  case "${TARGETARCH}" in \
    amd64|x86_64) ts_arch=amd64 ;; \
    arm64|aarch64) ts_arch=arm64 ;; \
    arm|armv7l) ts_arch=arm ;; \
    *) echo "unsupported arch: ${TARGETARCH}" >&2; exit 1 ;; \
  esac; \
  curl -fsSL "https://pkgs.tailscale.com/stable/tailscale_${TS_VERSION}_${ts_arch}.tgz" \
    | tar -xz -C /tmp; \
  # tarball unpacks to tailscale_<ver>_<arch>/ regardless of "latest" alias
  bin_dir="$(echo /tmp/tailscale_*_${ts_arch})"; \
  mv "${bin_dir}/tailscale"  /usr/local/bin/; \
  mv "${bin_dir}/tailscaled" /usr/local/bin/; \
  rm -rf "${bin_dir}"; \
  chmod +x /usr/local/bin/tailscale /usr/local/bin/tailscaled; \
  tailscale version

# Drop Alpine's default wide-open sample config; we ship our own template.
COPY squid.conf /etc/squid/squid.conf.template
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh \
  && mkdir -p /var/cache/squid /var/log/squid /run/squid \
  && chown -R squid:squid /var/cache/squid /var/log/squid /run/squid

VOLUME /var/lib/tailscale

EXPOSE 8888

ENTRYPOINT ["/entrypoint.sh"]
