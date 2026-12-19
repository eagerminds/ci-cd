#!/usr/bin/env bash
# PHP runner: Composer 2, common extensions and pcov for coverage.
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
for attempt in 1 2 3 4 5; do  # a mirror may be syncing
  apt-get update -qq && break
  (( attempt < 5 )) || exit 1
  sleep 30
done
# Headers to compile zip and intl (mbstring comes with the base image).
apt-get install -y -qq --no-install-recommends libzip-dev libicu-dev >/dev/null
# Only build extensions that are not already compiled into the base image.
loaded="$(php -m | tr '[:upper:]' '[:lower:]')"
missing=()
for ext in zip intl mbstring pdo_mysql bcmath; do
  grep -qx "$ext" <<< "$loaded" || missing+=("$ext")
done
grep -qx "zend opcache" <<< "$loaded" || missing+=(opcache)
if ((${#missing[@]})); then docker-php-ext-install -j"$(nproc)" "${missing[@]}" >/dev/null; fi
pecl install pcov >/dev/null && docker-php-ext-enable pcov
rm -rf /var/lib/apt/lists/* /tmp/pear
curl -fsSL https://getcomposer.org/installer -o /tmp/composer-setup.php
expected="$(curl -fsSL https://composer.github.io/installer.sig)"
actual="$(php -r "echo hash_file('sha384', '/tmp/composer-setup.php');")"
[[ "$expected" == "$actual" ]] || { echo "Composer installer checksum mismatch" >&2; exit 1; }
php /tmp/composer-setup.php --quiet --2 --install-dir=/usr/local/bin --filename=composer
rm -f /tmp/composer-setup.php
php --version
composer --version
