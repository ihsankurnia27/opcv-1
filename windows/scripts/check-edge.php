<?php
/**
 * UVLS Windows bundle edge connectivity check.
 *
 * Runs as scripts/check-edge.php inside the bundle. Loads app/gauge_api.php,
 * POSTs scripts/fixtures/gauge.jpg to GAUGE_API_URL with the same multipart
 * fields as app/proses_testing.php, validates the response, prints one JSON
 * summary line, and exits 0 on success or 1 on failure.
 *
 * This script never writes to the database or to disk.
 */

$BundleRoot = dirname(__DIR__);
$ApiFile = $BundleRoot . '/app/gauge_api.php';
$FixturePath = $BundleRoot . '/scripts/fixtures/gauge.jpg';

$ApiUrl = '';
$HttpCode = 0;
$Value = null;
$Angle = null;
$AnnotatedBytes = 0;
$Error = '';

if (!is_file($ApiFile)) {
    $Error = 'Missing app/gauge_api.php.';
} else {
    require_once $ApiFile;

    if (!function_exists('gauge_api_default_url') || !function_exists('gauge_api_init')) {
        $Error = 'app/gauge_api.php does not define gauge_api_default_url() and gauge_api_init().';
    } else {
        $ApiUrl = gauge_api_default_url();
    }
}

if ($Error === '' && (!is_file($FixturePath) || !is_readable($FixturePath))) {
    $Error = 'Missing or unreadable fixture scripts/fixtures/gauge.jpg.';
}

if ($Error === '' && $ApiUrl === '') {
    $Error = 'GAUGE_API_URL is empty.';
}

if ($Error === '') {
    $MimeType = 'image/jpeg';
    if (function_exists('mime_content_type')) {
        $DetectedMime = mime_content_type($FixturePath);
        if (is_string($DetectedMime) && $DetectedMime !== '') {
            $MimeType = $DetectedMime;
        }
    }

    $Ch = gauge_api_init($ApiUrl, 60);
    curl_setopt($Ch, CURLOPT_POST, true);
    curl_setopt($Ch, CURLOPT_POSTFIELDS, [
        'image' => new CURLFile($FixturePath, $MimeType, basename($FixturePath)),
        'min_angle' => 45.0,
        'max_angle' => 315.0,
        'min_value' => 0.0,
        'max_value' => 10.0,
        'center_offset_y' => 0,
        'inner_ratio' => 0.60,
        'outer_ratio' => 0.80,
        'blur_kernel' => 5,
        'threshold_block' => 0,
        'threshold_c' => 5,
        'need_annotation' => 'true',
    ]);

    $RawResponse = curl_exec($Ch);
    $HttpCode = (int) curl_getinfo($Ch, CURLINFO_HTTP_CODE);
    $CurlError = curl_error($Ch);
    $CurlErrno = curl_errno($Ch);
    curl_close($Ch);

    if ($RawResponse === false) {
        $Error = 'cURL error ' . $CurlErrno . ': ' . $CurlError;
    } elseif ($HttpCode !== 200) {
        $Error = 'Edge API returned HTTP ' . $HttpCode . ' (expected 200).';
    } else {
        $Decoded = json_decode($RawResponse, true);
        if (!is_array($Decoded)) {
            $Error = 'Edge API response is not valid JSON.';
        } elseif (isset($Decoded['error'])) {
            $ErrorText = 'unspecified';
            if (is_scalar($Decoded['error'])) {
                $ErrorText = (string) $Decoded['error'];
            }
            $Error = 'Edge API returned error: ' . $ErrorText;
        } elseif (!array_key_exists('value', $Decoded) || !(is_int($Decoded['value']) || is_float($Decoded['value']))) {
            $Error = 'Edge API response has no numeric value.';
        } elseif (!array_key_exists('angle', $Decoded) || !(is_int($Decoded['angle']) || is_float($Decoded['angle']))) {
            $Error = 'Edge API response has no numeric angle.';
        } elseif (!isset($Decoded['annotated_image']) || !is_string($Decoded['annotated_image']) || $Decoded['annotated_image'] === '') {
            $Error = 'Edge API response has an empty annotated_image.';
        } else {
            $DecodedAnnotation = base64_decode($Decoded['annotated_image'], true);
            if ($DecodedAnnotation === false || strlen($DecodedAnnotation) === 0) {
                $Error = 'Edge API response annotated_image is not non-empty base64.';
            } else {
                $Value = $Decoded['value'];
                $Angle = $Decoded['angle'];
                $AnnotatedBytes = strlen($DecodedAnnotation);
            }
        }
    }
}

$Ok = ($Error === '');
$Summary = [
    'ok' => $Ok,
    'url' => $ApiUrl,
    'fixture' => 'scripts/fixtures/gauge.jpg',
    'http_code' => $HttpCode,
    'value' => $Value,
    'angle' => $Angle,
    'annotated_image_bytes' => $AnnotatedBytes,
    'error' => $Error,
];

echo json_encode($Summary, JSON_UNESCAPED_SLASHES) . PHP_EOL;
exit($Ok ? 0 : 1);
