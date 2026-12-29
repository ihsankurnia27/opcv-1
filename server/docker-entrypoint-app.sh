#!/bin/bash
# LEGACY: Docker development only. Not used by the native Windows deployment and
# not part of the Windows bundle. See windows/README.md.
set -e

apt-get update && apt-get install -y --no-install-recommends libcurl4-openssl-dev \
    && rm -rf /var/lib/apt/lists/*

docker-php-ext-install mysqli curl

a2enmod rewrite

exec apache2-foreground
