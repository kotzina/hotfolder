# Debian 13 ships glibc 2.41, which issues the clone3 syscall. Docker releases
# older than 20.10 block clone3 in their default seccomp profile and return
# EPERM instead of ENOSYS, so glibc cannot fall back and every forked process
# dies — apt then fails with "Problem executing scripts APT::Update::Post-Invoke".
# On such hosts build with an older base whose glibc predates clone3:
#   docker build --build-arg BASE_IMAGE=debian:bullseye-slim .
ARG BASE_IMAGE=debian:trixie-slim
FROM ${BASE_IMAGE}

LABEL org.opencontainers.image.title="Securikett Hotfolder" \
      org.opencontainers.image.description="SMB3-only Samba share serving /upload"

# docker-clean registers an apt Post-Invoke hook that wipes the package cache.
# It is pointless here (the cache is dropped below anyway) and its failures
# abort the whole apt run on hosts with a restrictive storage driver.
RUN rm -f /etc/apt/apt.conf.d/docker-clean \
    && apt-get update \
    && apt-get install --no-install-recommends -y samba smbclient \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /upload

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

EXPOSE 445/tcp

VOLUME ["/upload"]

# smbclient -L is unusable here: it needs credentials (guest access is off) and
# depends on RPC share enumeration. Check the daemon and the listening port instead.
HEALTHCHECK --interval=30s --timeout=10s --start-period=15s --retries=3 \
    CMD smbcontrol smbd ping >/dev/null 2>&1 && bash -c '</dev/tcp/127.0.0.1/445' || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
