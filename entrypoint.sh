#!/bin/sh
#
# Configures a SMB3-only Samba share from environment variables and runs smbd
# in the foreground as PID 1.
#
set -eu

: "${SMB_USER:?SMB_USER is required}"
: "${SMB_PASSWORD:?SMB_PASSWORD is required}"

SMB_UID="${SMB_UID:-1000}"
SMB_GID="${SMB_GID:-1000}"
SHARE_NAME="${SHARE_NAME:-hotfolder}"
SHARE_PATH="${SHARE_PATH:-/upload}"
SMB_WORKGROUP="${SMB_WORKGROUP:-WORKGROUP}"
SMB_ENCRYPT="${SMB_ENCRYPT:-desired}"
SMB_READONLY="${SMB_READONLY:-no}"
SMB_LOG_LEVEL="${SMB_LOG_LEVEL:-1}"
SMB_ENABLE_BROWSING="${SMB_ENABLE_BROWSING:-no}"

# --- account -----------------------------------------------------------------
# The share is exported as this unprivileged user; the same uid/gid must be used
# by any sibling container mounting SHARE_PATH.

if ! getent group "$SMB_GID" >/dev/null 2>&1; then
    groupadd -g "$SMB_GID" "$SMB_USER"
fi
SMB_GROUP="$(getent group "$SMB_GID" | cut -d: -f1)"

if ! getent passwd "$SMB_UID" >/dev/null 2>&1; then
    useradd -u "$SMB_UID" -g "$SMB_GID" -M -d "$SHARE_PATH" -s /usr/sbin/nologin "$SMB_USER"
fi
SMB_LOGIN="$(getent passwd "$SMB_UID" | cut -d: -f1)"

# Set unconditionally so a changed SMB_PASSWORD takes effect on restart.
printf '%s\n%s\n' "$SMB_PASSWORD" "$SMB_PASSWORD" | smbpasswd -s -a "$SMB_LOGIN" >/dev/null
smbpasswd -e "$SMB_LOGIN" >/dev/null

# --- share directory ---------------------------------------------------------
# setgid bit: files created by SMB clients inherit the group, so the app
# container can delete them.

mkdir -p "$SHARE_PATH"
chown "$SMB_UID:$SMB_GID" "$SHARE_PATH"
chmod 2775 "$SHARE_PATH"

# --- version differences ------------------------------------------------------
# Samba 4.16 moved the RPC services out of smbd into separate rpcd_* helpers,
# started by samba-dcerpcd. The presence of that binary tells the two eras apart:
#   - new: share enumeration needs the extra daemon, gated by SMB_ENABLE_BROWSING
#   - old: RPC runs inside smbd, browsing works out of the box
# The stdout logging flag was renamed in the same era.

DCERPCD=/usr/libexec/samba/samba-dcerpcd
if [ -x "$DCERPCD" ]; then
    SPLIT_RPC=yes
else
    SPLIT_RPC=no
fi

if smbd --help 2>&1 | grep -q -- '--debug-stdout'; then
    LOG_FLAG=--debug-stdout
else
    LOG_FLAG=--log-stdout
fi

# --- configuration -----------------------------------------------------------
# Share enumeration (browsing \\<host> to see the share list) runs over the srvsvc
# RPC pipe. Connecting directly to \\<host>\<share> does not.

RPC_SETTING=""
if [ "$SPLIT_RPC" = "yes" ]; then
    if [ "$SMB_ENABLE_BROWSING" = "yes" ]; then
        RPC_SETTING="   rpc start on demand helpers = no"
    else
        RPC_SETTING="   rpc start on demand helpers = yes"
    fi
fi

cat > /etc/samba/smb.conf <<EOF
[global]
   workgroup = ${SMB_WORKGROUP}
   server string = Securikett Hotfolder
   security = user
   map to guest = never
   server min protocol = SMB3
   server max protocol = SMB3
   client min protocol = SMB3
   smb encrypt = ${SMB_ENCRYPT}
   disable netbios = yes
   smb ports = 445
   load printers = no
   printing = bsd
   printcap name = /dev/null
   disable spoolss = yes
   logging = stdout
   log level = ${SMB_LOG_LEVEL}
   panic action = /bin/true

${RPC_SETTING}

   # Without an explicit range the rpcd_* helper daemons abort on startup.
   idmap config * : backend = tdb
   idmap config * : range = 3000-7999

[${SHARE_NAME}]
   path = ${SHARE_PATH}
   browseable = yes
   read only = ${SMB_READONLY}
   valid users = ${SMB_LOGIN}
   force user = ${SMB_LOGIN}
   force group = ${SMB_GROUP}
   create mask = 0664
   directory mask = 0775
   veto files = /.DS_Store/._*/Thumbs.db/desktop.ini/
   delete veto files = yes
EOF

testparm -s >/dev/null

# --- optional RPC daemon -----------------------------------------------------

if [ "$SPLIT_RPC" = "yes" ] && [ "$SMB_ENABLE_BROWSING" = "yes" ]; then
    # rpcd_classic needs a machine SID; a fresh container has none.
    net getlocalsid >/dev/null 2>&1 || true
    net setdomainsid "$(net getlocalsid | sed 's/.*: //')" >/dev/null 2>&1 || true
    "$DCERPCD" --libexec-rpcds
    echo "hotfolder: samba-dcerpcd started (share browsing enabled)"
fi

echo "hotfolder: sharing ${SHARE_PATH} as //<host>/${SHARE_NAME} (SMB3 only, user ${SMB_LOGIN}, ${SMB_UID}:${SMB_GID})"

exec smbd --foreground --no-process-group "$LOG_FLAG" "$@"
