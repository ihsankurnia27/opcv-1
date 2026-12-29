<?php
$app_timezone = getenv('APP_TIMEZONE') ?: 'Asia/Jakarta';
date_default_timezone_set($app_timezone);

$db_host = getenv('DB_HOST');
$db_user = getenv('DB_USER');
$db_pass = getenv('DB_PASS');
$db_name = getenv('DB_NAME');
$db_port = (int)(getenv('DB_PORT') ?: '3306');

if ($db_host === false || $db_host === '' ||
    $db_user === false || $db_user === '' ||
    $db_pass === false || $db_pass === '' ||
    $db_name === false || $db_name === '') {
    error_log('Database configuration error: DB_HOST, DB_USER, DB_PASS and DB_NAME must be set.');
    http_response_code(500);
    die('Database configuration error.');
}

$koneksi = mysqli_connect($db_host, $db_user, $db_pass, $db_name, $db_port);
if (!$koneksi) {
    http_response_code(500);
    die('Database connection failed: ' . mysqli_connect_error());
}

$mysql_timezone = getenv('MYSQL_TIMEZONE') ?: '+07:00';
mysqli_query($koneksi, "SET time_zone = '" . mysqli_real_escape_string($koneksi, $mysql_timezone) . "'");
?>
