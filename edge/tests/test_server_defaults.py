"""Test that edge defaults point at the Windows app server.

Verifies:
  - app.api.load_config() defaults to the Windows URL and an empty API key
  - index.html input defaults show the Windows URL and an empty API key, with
    no stale Docker/staging host or placeholder secret
  - config.json.example is valid JSON with the Windows URL, automatic_reading
    enabled, and a placeholder (not real) API key
  - docker-compose.yml no longer injects SERVER_API_URL / EDGE_API_KEY or
    stale hosts / placeholder secrets
"""

import json
import os
import re
import sys
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import app.api as edge_api  # noqa: E402

EDGE_DIR = Path(__file__).parent.parent
INDEX_HTML = EDGE_DIR / "app" / "static" / "index.html"
CONFIG_EXAMPLE = EDGE_DIR / "config.json.example"
DOCKER_COMPOSE = EDGE_DIR / "docker-compose.yml"

WINDOWS_URL = "http://192.168.127.143:8082/api/receive_reading.php"
STALE_STRINGS = ("uvls-app", "192.168.127.243", "changeme")


def _read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


class TestApiDefaults:
    def test_load_config_missing_file_uses_windows_defaults(self, tmp_path):
        missing = tmp_path / "missing.json"
        with patch("app.api.CONFIG_PATH", missing):
            cfg = edge_api.load_config()
        assert cfg["server_api_url"] == WINDOWS_URL
        assert cfg["api_key"] == ""

    def test_interval_slider_range_unchanged(self):
        html = _read(INDEX_HTML)
        assert re.search(
            r"interval_seconds\s*:\s*\{\s*min\s*:\s*30\s*,\s*max\s*:\s*86400\s*,\s*step\s*:\s*30\s*\}",
            html,
        ), "SLIDER_RANGES.interval_seconds must stay min 30, max 86400, step 30"


class TestIndexHtmlDefaults:
    @classmethod
    def setup_class(cls):
        cls.html = _read(INDEX_HTML)

    def test_server_url_input_defaults_to_windows_url(self):
        assert f'value="{WINDOWS_URL}"' in self.html

    def test_server_url_label_mentions_windows_server(self):
        assert "Defaults to the Windows app server." in self.html
        assert "Defaults to the PHP app server." not in self.html

    def test_api_key_input_defaults_to_empty(self):
        tag_match = re.search(r"<input[^>]*id=\"api_key\"[^>]*>", self.html)
        assert tag_match, 'No <input id="api_key"> found in index.html'
        tag = tag_match.group(0)
        assert re.search(r'\bvalue=""', tag), f'api_key input must have value="", got: {tag}'

    def test_no_stale_hosts_or_placeholder_secret(self):
        for stale in STALE_STRINGS:
            assert stale not in self.html, f"index.html still contains stale string: {stale}"


class TestConfigExample:
    @classmethod
    def setup_class(cls):
        cls.data = json.loads(_read(CONFIG_EXAMPLE))

    def test_valid_json_with_windows_url(self):
        assert self.data["server_api_url"] == WINDOWS_URL

    def test_automatic_reading_true(self):
        assert self.data["automatic_reading"] is True

    def test_api_key_is_placeholder(self):
        assert self.data["api_key"] == "CHANGE_ME"

    def test_keeps_existing_keys(self):
        assert self.data["interval_seconds"] == 300
        assert self.data["point"] == "PG-1043"


class TestDockerCompose:
    @classmethod
    def setup_class(cls):
        cls.compose = _read(DOCKER_COMPOSE)

    def test_no_server_url_or_edge_api_key_env(self):
        assert "SERVER_API_URL" not in self.compose
        assert "EDGE_API_KEY" not in self.compose

    def test_no_stale_host_or_placeholder_secret(self):
        for stale in ("192.168.127.243", "changeme"):
            assert stale not in self.compose, f"docker-compose.yml still contains: {stale}"

    def test_keeps_required_env_and_services(self):
        assert "CONFIG_PATH: /app/runtime/config.json" in self.compose
        assert "FRAME_API_URL: https://edge-gauge:8765/api/frame.jpg" in self.compose
        assert "FRAME_API_CA_FILE: /app/cert.pem" in self.compose
        for service in ("api:", "pusher:", "redirect:"):
            assert service in self.compose
        for device in ("/dev/video1", "/dev/video2", "/dev/media1"):
            assert device in self.compose
