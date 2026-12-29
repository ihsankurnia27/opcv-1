# LEGACY: Docker development only. Not used by the native Windows deployment and
# not part of the Windows bundle. See windows/README.md.
FROM php:8.3-apache

RUN apt-get update && apt-get install -y --no-install-recommends     libcurl4-openssl-dev     || apt-get install -y --no-install-recommends        libcurl4-openssl-dev        || true

RUN docker-php-ext-install mysqli curl 2>/dev/null || docker-php-ext-install mysqli

RUN a2enmod rewrite

ENV TZ=Asia/Jakarta
