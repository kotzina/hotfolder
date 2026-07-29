FROM debian:trixie-slim

LABEL org.opencontainers.image.title="Securikett Hotfolder" \
      org.opencontainers.image.description="SMB3-only Samba share serving /upload"

RUN apt-get update \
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
