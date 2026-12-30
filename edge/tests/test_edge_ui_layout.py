"""
Static UI contract tests for the desktop two-pane edge workspace.

Verifies the single-file edge UI (edge/app/static/index.html) keeps:
  - a desktop camera-left / settings-right 3:2 grid with a mobile fallback
  - camera controls inside Basic Settings (not inside Advanced settings)
  - a single-column Basic Settings stack
  - visible keyboard focus styles, AA placeholder subtitle contrast and
    reduced-motion support
  - desktop Edge Cam auto-start, explicit stream states, manual-stop and
    error suppression, and placeholder/live-region contracts
"""

import re
from pathlib import Path

EDGE_DIR = Path(__file__).parent.parent
INDEX_HTML = EDGE_DIR / "app" / "static" / "index.html"


def _read_index() -> str:
    return INDEX_HTML.read_text(encoding="utf-8")


def _norm(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip()


def _style_block(html: str) -> str:
    match = re.search(r"<style>(.*?)</style>", html, re.DOTALL)
    assert match, "Could not find <style> block in index.html"
    return match.group(1)


def _rules(css: str, selector: str) -> list[str]:
    """Return the declaration bodies of every `<selector> { ... }` block."""
    pattern = re.compile(re.escape(selector) + r"\s*\{([^}]*)\}")
    return [_norm(body) for body in pattern.findall(css)]


def _media_blocks(css: str, query: str) -> list[str]:
    """Return the inner text of every @media block whose condition contains query."""
    wanted = _norm(query)
    blocks = []
    for match in re.finditer(r"@media\s*\(([^)]*)\)\s*\{", css):
        if wanted not in _norm(match.group(1)):
            continue
        start = match.end()
        depth = 1
        i = start
        while i < len(css) and depth > 0:
            if css[i] == "{":
                depth += 1
            elif css[i] == "}":
                depth -= 1
            i += 1
        blocks.append(css[start : i - 1])
    return blocks


def _function_body(js: str, name: str) -> str:
    """Extract the body of a top-level JS function by brace counting."""
    match = re.search(r"function\s+" + re.escape(name) + r"\s*\([^)]*\)\s*\{", js)
    assert match, f"function {name}() not found in index.html"
    start = match.end()
    depth = 1
    i = start
    while i < len(js) and depth > 0:
        if js[i] == "{":
            depth += 1
        elif js[i] == "}":
            depth -= 1
        i += 1
    return js[start : i - 1]


def _has_rule_with(css: str, selector: str, *needles: str) -> bool:
    return any(all(needle in body for needle in needles) for body in _rules(css, selector))


class TestDesktopTwoPaneLayout:
    def test_desktop_grid_is_camera_left_settings_right_3_to_2(self):
        css = _style_block(_read_index())
        assert _has_rule_with(
            css, ".main-grid", "grid-template-columns: minmax(0, 3fr) minmax(360px, 2fr)"
        ), ".main-grid must be a 3fr/2fr grid with a 360px settings minimum"
        assert _has_rule_with(
            css, ".feed-col", "min-width: 0", "grid-column: 1", "order: 1"
        ), ".feed-col must be the left (grid-column: 1) pane"
        assert _has_rule_with(
            css, ".config-col", "min-width: 0", "grid-column: 2", "order: 2"
        ), ".config-col must be the right (grid-column: 2) pane"

    def test_mobile_grid_is_single_column_with_settings_first(self):
        css = _style_block(_read_index())
        blocks = _media_blocks(css, "max-width: 960px")
        assert blocks, "Expected a @media (max-width: 960px) block"
        mobile_css = "\n".join(blocks)
        assert _has_rule_with(
            mobile_css, ".main-grid", "display: flex", "flex-direction: column"
        ), "Mobile .main-grid must collapse to a single flex column"
        assert _has_rule_with(
            mobile_css, ".config-col", "order: 1"
        ), "Mobile .config-col must be order 1 (settings first)"
        assert _has_rule_with(
            mobile_css, ".feed-col", "order: 2"
        ), "Mobile .feed-col must be order 2 (feed below settings)"


class TestBasicSettingsComposition:
    def test_camera_controls_card_is_in_basic_not_advanced(self):
        html = _read_index()
        body = _function_body(html, "buildSettingsLayout")
        assert "findCard('Camera Controls (V4L2)')" in body
        assert (
            "basic.append(cameraCard, cameraControls, pointCard, rangeCard, scheduleCard);"
            in body
        ), "Basic Settings must append Camera -> Camera Controls -> point -> range -> schedule"
        assert re.search(
            r"advancedCards\s*=\s*cards\.filter\([^;]*card\s*!==\s*cameraControls[^;]*\);",
            body,
        ), "Camera Controls must be excluded from advancedCards"
        summary = re.search(r"advanced\.innerHTML\s*=\s*'([^']*)'", body)
        assert summary, "Could not find the Advanced settings summary markup"
        assert "Camera controls" not in summary.group(1), (
            "Advanced summary must no longer advertise camera controls"
        )
        assert "Detection, filtering, connection, presets, and help" in summary.group(1)

    def test_advanced_settings_is_appended_to_config_column(self):
        html = _read_index()
        body = _function_body(html, "buildSettingsLayout")
        assert "configCol.replaceChildren(basic);" in body
        assert "configCol.append(advanced);" in body
        assert "mainGrid.append(advanced)" not in html, (
            "Advanced settings must be appended to .config-col, not .main-grid"
        )

    def test_basic_camera_control_ids_preserved(self):
        html = _read_index()
        for element_id in (
            "cam_brightness_slider",
            "cam_contrast_slider",
            "cam_gain_slider",
            "cam_exposure_absolute_slider",
            "cam_auto_exposure",
            "btn-camera-apply",
            "camera_id",
            "cam_resolution",
        ):
            assert f'id="{element_id}"' in html, f"Missing #{element_id}"
        for symbol in (
            "function getCameraSettings()",
            "function refreshCameraControls(",
            "function applyCameraControls()",
            "const CAMERA_NUMBER_FIELDS",
            "resetCard('camera')",
        ):
            assert symbol in html, f"Missing preserved behavior: {symbol}"

    def test_basic_workflow_is_single_column_stack(self):
        css = _style_block(_read_index())
        bodies = _rules(css, ".basic-workflow")
        assert bodies, "Expected a .basic-workflow rule"
        assert any(
            "display: flex" in body and "flex-direction: column" in body
            for body in bodies
        ), ".basic-workflow must be a single-column flex stack"
        for body in bodies:
            assert "grid-template-columns" not in body, (
                ".basic-workflow must no longer use a grid template"
            )


class TestAccessibilityAndContrast:
    def test_focus_visible_styles_present(self):
        css = _style_block(_read_index())
        rules = re.findall(r"([^{}]*:focus-visible[^{}]*)\{([^}]*)\}", css)
        assert rules, "Expected at least one :focus-visible rule"
        matching_bodies = [
            _norm(body)
            for selectors, body in rules
            if all(
                selector in selectors
                for selector in (
                    "button:focus-visible",
                    ".btn:focus-visible",
                    ".feed-tab:focus-visible",
                    'input:focus-visible',
                    'input[type="range"]:focus-visible',
                    "select:focus-visible",
                    "summary:focus-visible",
                )
            )
        ]
        assert matching_bodies, (
            "Expected a :focus-visible rule covering button, .btn, .feed-tab, input, "
            'input[type="range"], select and summary'
        )
        assert any(
            "outline: 2px solid var(--md-primary)" in body
            and "outline-offset: 2px" in body
            for body in matching_bodies
        ), "Focus ring must be `outline: 2px solid var(--md-primary); outline-offset: 2px;`"

    def test_placeholder_sub_contrast_fixed(self):
        css = _style_block(_read_index())
        bodies = _rules(css, ".feed-placeholder .sub")
        assert bodies, "Expected a .feed-placeholder .sub rule"
        body = bodies[-1]
        assert "color: var(--md-on-surface-variant)" in body
        assert "opacity: .6" not in body
        assert "opacity:0.6" not in body
        assert not re.search(r"opacity\s*:\s*\.?0?\.6\b", body), (
            ".feed-placeholder .sub must not reduce opacity (fails WCAG AA contrast)"
        )

    def test_reduced_motion_media_query_present(self):
        css = _style_block(_read_index())
        blocks = _media_blocks(css, "prefers-reduced-motion: reduce")
        assert blocks, "Expected a @media (prefers-reduced-motion: reduce) block"
        assert any("transition: none" in block for block in blocks), (
            "Reduced-motion block must disable transitions with `transition: none`"
        )


class TestStreamAutoStartAndStates:
    def test_desktop_autostart_sequence(self):
        html = _read_index()
        autostart = _norm(_function_body(html, "maybeAutoStartStream"))
        assert autostart, "maybeAutoStartStream() must exist"
        desktop = _norm(_function_body(html, "isDesktopViewport"))
        assert "window.matchMedia('(min-width: 961px)').matches" in desktop, (
            "isDesktopViewport() must use matchMedia('(min-width: 961px)')"
        )
        assert "isDesktopViewport()" in autostart, (
            "maybeAutoStartStream() must check the desktop viewport"
        )
        init = _function_body(html, "init")
        assert "await enumerateCameras();" in init
        assert "maybeAutoStartStream();" in init
        assert init.index("await enumerateCameras();") < init.index("maybeAutoStartStream();"), (
            "init() must await enumerateCameras() before calling maybeAutoStartStream()"
        )
        assert "setTimeout(fetchPoints, 500)" not in html
        assert "setTimeout(enumerateCameras, 600)" not in html
        assert "await fetchPoints" not in init
        assert init.index("maybeAutoStartStream();") < init.index("fetchPoints();"), (
            "fetchPoints() must not be awaited before maybeAutoStartStream()"
        )

    def test_manual_stop_suppresses_autostart(self):
        html = _read_index()
        toggle = _norm(_function_body(html, "toggleStream"))
        stop_branch = "if (streamActive) { streamUserStopped = true; stopStream(); return; }"
        assert stop_branch in toggle, (
            "toggleStream() stop branch must set streamUserStopped = true before stopStream()"
        )
        start_reset = "streamUserStopped = false; streamStartFailed = false;"
        assert start_reset in toggle, (
            "toggleStream() start branch must reset streamUserStopped and streamStartFailed"
        )
        assert toggle.index(stop_branch) < toggle.index(start_reset)
        autostart = _norm(_function_body(html, "maybeAutoStartStream"))
        assert (
            "if (!isDesktopViewport() || cameraMode !== 'edge' || streamActive || streamUserStopped || streamStartFailed) return false;"
            in autostart
        ), "maybeAutoStartStream() must return false when streamUserStopped is true"

    def test_stream_placeholder_copy_and_ids(self):
        html = _read_index()
        assert 'id="feed-placeholder-title"' in html
        assert 'id="feed-placeholder-sub"' in html
        assert 'id="feed-placeholder"' in html
        assert "STREAM_START_TIMEOUT_MS = 12000" in html, (
            "The no-first-frame timeout must be 12000 ms"
        )
        for title, subtitle in (
            ("No Camera Feed", "Select source and press Start"),
            ("Connecting to Edge camera…", "Waiting for the first frame"),
            ("Edge camera unavailable", "Check the camera and press Start to retry"),
            ("Edge camera unavailable", "No frame received - press Start to retry"),
        ):
            assert f"setFeedPlaceholder('{title}', '{subtitle}'" in html, (
                f"Missing placeholder copy: {title!r} / {subtitle!r}"
            )
        css = _style_block(html)
        assert _has_rule_with(
            css,
            '.feed-placeholder[data-state="error"] #feed-placeholder-title',
            "color: var(--md-error)",
        ), "Error placeholder title must use the exact scoped selector and var(--md-error)"
        bare_error_selectors = [
            selector.strip()
            for selector in re.findall(r"([^{}]+)\{", css)
            if selector.strip() == '[data-state="error"]'
        ]
        assert not bare_error_selectors, (
            "Never use a bare [data-state=\"error\"] selector (it would match .overview-value)"
        )

    def test_camera_id_fallback_in_stream_url(self):
        html = _read_index()
        body = _function_body(html, "startEdgeStream")
        cam_id_line = (
            "const camId = q('camera_id').value || q('camera_id').dataset.saved || '0';"
        )
        assert cam_id_line in body, (
            "startEdgeStream() must fall back to dataset.saved and then '0'"
        )
        url_line = (
            "const url = API + '/api/stream?camera_id=' + camId + '&w=' + w + '&h=' + h + "
            "'&mode=' + mode + '&fps=' + fps + '&q=' + qval;"
        )
        assert url_line in body, "startEdgeStream() must keep the stream URL query"
        assert body.index(cam_id_line) < body.index(url_line)
        assert "&t=' + Date.now()" in body, (
            "startEdgeStream(true) must keep the reconnect timestamp parameter"
        )

    def test_live_region_announcer(self):
        html = _read_index()
        assert (
            '<div id="feed-live-status" class="sr-only" role="status" aria-live="polite">'
            in html
        ), "The single live region must be permanently present in the markup"
        placeholder_tag = re.search(
            r'<div[^>]*id="feed-placeholder"[^>]*>', html
        )
        assert placeholder_tag, "#feed-placeholder markup not found"
        tag = placeholder_tag.group(0)
        assert 'data-state="idle"' in tag
        assert "aria-live" not in tag, "#feed-placeholder must not be a live region"
        assert "role=" not in tag, "#feed-placeholder must not carry a role"
        css = _style_block(html)
        assert _rules(css, ".sr-only"), "Expected .sr-only CSS for the live region"
        setter = _function_body(html, "setFeedPlaceholder")
        assert (
            "placeholder.style.display = state === 'live' ? 'none' : 'flex';"
            in setter
        ), "setFeedPlaceholder must hide on live and show otherwise"
        assert "placeholder.dataset.state = state;" in setter
        stream = _function_body(html, "startEdgeStream")
        onload_start = stream.index("img.onload")
        onerror_start = stream.index("img.onerror")
        assert "setFeedPlaceholder('Edge camera live', '', 'live')" in stream[
            onload_start:onerror_start
        ], "img.onload must announce the live state"

    def test_failed_start_flag_blocks_autostart(self):
        html = _read_index()
        stream = _function_body(html, "startEdgeStream")
        onerror_start = stream.index("img.onerror")
        timer_start = stream.index("streamStartTimer = setTimeout")
        assert "streamStartFailed = true;" in stream[onerror_start:timer_start], (
            "img.onerror must set streamStartFailed = true"
        )
        assert "streamStartFailed = true;" in stream[timer_start:], (
            "The start timeout callback must set streamStartFailed = true"
        )
        autostart = _norm(_function_body(html, "maybeAutoStartStream"))
        assert "streamStartFailed" in autostart, (
            "maybeAutoStartStream() must check streamStartFailed"
        )
        toggle = _norm(_function_body(html, "toggleStream"))
        assert "streamStartFailed = false;" in toggle, (
            "Manual start must reset streamStartFailed"
        )

    def test_desktop_breakpoint_change_listener(self):
        html = _read_index()
        assert "const desktopQuery = window.matchMedia('(min-width: 961px)');" in html
        assert (
            "desktopQuery.addEventListener('change', event => { if (event.matches) maybeAutoStartStream(); });"
            in html
        ), "Entering the desktop breakpoint must call maybeAutoStartStream()"
