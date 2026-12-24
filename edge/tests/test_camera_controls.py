from app.camera_controls import _parse_capture_sizes, _parse_controls
from app.config_utils import as_bool, normalize_config, parse_resolution


def test_bool_strings_are_not_truthy_by_accident():
    assert as_bool("0") is False
    assert as_bool("false") is False
    assert as_bool("1") is True
    assert normalize_config({"use_clahe": "0", "cam_auto_exposure": "false"}) == {
        "use_clahe": False, "cam_auto_exposure": False
    }


def test_resolution_parser():
    assert parse_resolution("640x480") == (640, 480)
    assert parse_resolution("0x0") is None
    assert parse_resolution("bad") is None


def test_v4l2_control_parser_reads_real_ranges():
    controls = _parse_controls(
        "brightness 0x00980900 (int) : min=-128 max=127 step=1 default=0 value=74\n"
        "contrast 0x00980901 (int) : min=0 max=63 step=1 default=32 value=40\n"
    )
    assert controls["brightness"].minimum == -128
    assert controls["brightness"].value == 74
    assert controls["contrast"].maximum == 63


def test_capture_sizes_prefer_mjpeg_and_deduplicate_modes():
    listing = """Type: Video Capture
        [0]: 'MJPG' (Motion-JPEG)
            Size: Discrete 640x480
            Size: Discrete 160x120
            Size: Discrete 640x480
        [1]: 'YUYV' (YUYV)
            Size: Discrete 1920x1080
    """
    assert _parse_capture_sizes(listing) == [(160, 120), (640, 480)]
    assert _parse_capture_sizes("Type: Metadata Capture") == []
