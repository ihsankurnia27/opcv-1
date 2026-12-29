<?php
function gauge_api_default_url() {
    return getenv('GAUGE_API_URL') ?: 'https://edge-gauge:8765/detect';
}

function gauge_api_init($url, $timeout) {
    $ch = curl_init($url);
    curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
    curl_setopt($ch, CURLOPT_TIMEOUT, $timeout);
    curl_setopt($ch, CURLOPT_SSL_VERIFYPEER, true);
    curl_setopt($ch, CURLOPT_SSL_VERIFYHOST, 2);

    $ca_file = getenv('GAUGE_API_CA_FILE');
    if ($ca_file !== false && $ca_file !== '') {
        curl_setopt($ch, CURLOPT_CAINFO, $ca_file);
    }

    $resolve = getenv('GAUGE_API_RESOLVE');
    if ($resolve !== false && $resolve !== '') {
        curl_setopt($ch, CURLOPT_RESOLVE, [$resolve]);
    }

    return $ch;
}
