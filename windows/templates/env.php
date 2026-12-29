<?php
/**
 * UVLS Windows environment loader (auto_prepend_file).
 *
 * Reads config/server.env (the file lives next to this script because this
 * script is installed as config/env.php), applies only allowlisted keys and
 * never overwrites a variable that is already present in the process
 * environment. Missing/unreadable configuration or an empty required value
 * fails closed: web requests get HTTP 500 "Server configuration error",
 * CLI gets the same generic message on STDERR and exit code 1.
 */
declare(strict_types=1);

(function (): void {
    $envFile = __DIR__ . '/server.env';

    $allowlist = [
        'APP_TIMEZONE',
        'MYSQL_TIMEZONE',
        'DB_HOST',
        'DB_PORT',
        'DB_NAME',
        'DB_USER',
        'DB_PASS',
        'EDGE_API_KEY',
        'GAUGE_API_URL',
        'GAUGE_API_CA_FILE',
        'GAUGE_API_RESOLVE',
        'MYSQL_ROOT_USER',
        'MYSQL_ROOT_PASS',
    ];

    $required = [
        'APP_TIMEZONE',
        'MYSQL_TIMEZONE',
        'DB_HOST',
        'DB_PORT',
        'DB_NAME',
        'DB_USER',
        'DB_PASS',
        'EDGE_API_KEY',
        'GAUGE_API_URL',
        'GAUGE_API_CA_FILE',
    ];

    $fail = static function (string $detail): void {
        error_log('UVLS configuration error: ' . $detail);
        if (PHP_SAPI === 'cli' || PHP_SAPI === 'phpdbg') {
            fwrite(STDERR, "Server configuration error\n");
            exit(1);
        }
        if (!headers_sent()) {
            http_response_code(500);
            header('Content-Type: text/plain; charset=utf-8');
        }
        echo 'Server configuration error';
        exit(1);
    };

    if (!is_file($envFile) || !is_readable($envFile)) {
        $fail('config/server.env is missing or unreadable');
    }

    $raw = @file_get_contents($envFile);
    if ($raw === false) {
        $fail('config/server.env could not be read');
    }

    if (strncmp($raw, "\xEF\xBB\xBF", 3) === 0) {
        $raw = substr($raw, 3);
    }

    $lines = preg_split('/\r\n|\n|\r/', $raw);
    if ($lines === false) {
        $fail('config/server.env could not be parsed');
    }

    $fileValues = [];
    foreach ($lines as $line) {
        $line = trim($line);
        if ($line === '' || $line[0] === '#' || $line[0] === ';') {
            continue;
        }

        $separator = strpos($line, '=');
        if ($separator === false) {
            $fail('config/server.env contains a malformed line');
        }

        $key = trim(substr($line, 0, $separator));
        $value = trim(substr($line, $separator + 1));

        if (preg_match('/^[A-Za-z_][A-Za-z0-9_]*$/', $key) !== 1) {
            $fail('config/server.env contains an invalid key');
        }
        if (strpos($value, "\0") !== false) {
            $fail('config/server.env contains an invalid value');
        }
        if (!in_array($key, $allowlist, true)) {
            continue;
        }

        $fileValues[$key] = $value;
    }

    $toApply = [];
    foreach ($allowlist as $key) {
        $existing = getenv($key);
        if ($existing !== false) {
            $effective = $existing;
        } elseif (array_key_exists($key, $fileValues)) {
            $effective = $fileValues[$key];
            $toApply[$key] = $effective;
        } else {
            $effective = '';
        }

        if (in_array($key, $required, true) && $effective === '') {
            $fail('a required setting is missing or empty');
        }
    }

    foreach ($toApply as $key => $value) {
        putenv($key . '=' . $value);
        $_ENV[$key] = $value;
    }
})();
