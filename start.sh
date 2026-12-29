#!/bin/bash
set -euo pipefail
umask 0027

: "${CLOUDRON_MYSQL_HOST:?}" "${CLOUDRON_MYSQL_PORT:?}" "${CLOUDRON_MYSQL_DATABASE:?}"
: "${CLOUDRON_MYSQL_USERNAME:?}" "${CLOUDRON_MYSQL_PASSWORD:?}" "${CLOUDRON_APP_ORIGIN:?}"

mkdir -p /app/data /run/apache2 /run/lock/apache2 /run/php/sessions
chmod 755 /run/apache2 /run/lock /run/lock/apache2 /run/php
chown www-data:www-data /run/php/sessions
chmod 700 /run/php/sessions
version=$(cat /app/code/upstream-version)

if [[ ! -d /app/data/public ]]; then
    echo 'Initializing iTop application files'
    mkdir -p /app/data/.initializing
    rsync -a /app/code/upstream/ /app/data/.initializing/
    printf '%s\n' "$version" > /app/data/.initializing/.cloudron-upstream-version
    mv /app/data/.initializing /app/data/public
fi

installed=$(cat /app/data/public/.cloudron-upstream-version 2>/dev/null || true)
case "$installed" in
    "$version") ;;
    3.3.0) ;; # Upstream releases with a tested upgrade to this one.
    *)
        echo "This package cannot migrate iTop '$installed' to $version. Restore the matching package and consult README.md." >&2
        exit 1
        ;;
esac
if [[ -f /app/data/.upgrade-in-progress ]]; then
    echo 'An earlier iTop upgrade did not finish. Inspect /app/data/upgrade.log and restore the backup taken before the update.' >&2
    exit 1
fi

# Refresh package-managed code, retaining iTop configuration and compiled models.
# The writable root is necessary because iTop renames env-* during setup.
rsync -a --delete \
    --exclude '/.cloudron-upstream-version' \
    --exclude '/conf/***' --exclude '/data/***' --exclude '/log/***' \
    --exclude '/extensions/***' --exclude '/env-*/***' \
    /app/code/upstream/ /app/data/public/

if [[ ! -f /app/data/setup-password ]]; then
    openssl rand -hex 24 > /app/data/setup-password
fi
htpasswd -iBc /app/data/setup.htpasswd setup < /app/data/setup-password > /dev/null

# Only Cloudron administrators should read this file, via the app File Manager.
{
    printf 'Setup URL: %s/setup/\nSetup HTTP username: setup\nSetup HTTP password: ' "$CLOUDRON_APP_ORIGIN"
    cat /app/data/setup-password
    printf '\nThe setup wizard is for extension maintenance. New instances are initialized automatically.\n'
    printf 'Initial iTop login details: /app/data/initial-admin.txt\n'
} > /app/data/initial-setup.txt
chmod 600 /app/data/setup-password /app/data/initial-setup.txt
chown root:www-data /app/data/setup.htpasswd
chmod 640 /app/data/setup.htpasswd
chown -R www-data:www-data /app/data/public
php8.4 /app/code/bootstrap.php
if [[ -f /app/data/cron.params ]]; then
    chown root:www-data /app/data/cron.params
    chmod 640 /app/data/cron.params
fi

if [[ "$installed" != "$version" ]]; then
    echo "Upgrading iTop from $installed to $version"
    # The marker stays behind if the upgrade fails, so a restart does not repeat it.
    touch /app/data/.upgrade-in-progress
    if ! /usr/local/bin/gosu www-data:www-data php8.4 /app/code/upgrade.php >> /app/data/upgrade.log 2>&1; then
        echo 'The iTop upgrade failed. Inspect /app/data/upgrade.log and restore the backup taken before the update.' >&2
        exit 1
    fi
    printf '%s\n' "$version" > /app/data/public/.cloudron-upstream-version
    rm /app/data/.upgrade-in-progress
fi

export APACHE_RUN_DIR=/run/apache2 APACHE_LOCK_DIR=/run/lock/apache2
export APACHE_LOG_DIR=/run/apache2 APACHE_PID_FILE=/run/apache2/apache2.pid
export APACHE_RUN_USER=www-data APACHE_RUN_GROUP=www-data
rm -f /run/apache2/apache2.pid
echo 'Starting iTop web server'
exec /usr/sbin/apache2 -DFOREGROUND
