from unittest.mock import Mock

import cv2
import numpy as np
from fastapi.testclient import TestClient

from app import api
import push_readings


def test_camera_config_save_restarts_for_device_change(tmp_path, monkeypatch):
    path = tmp_path / 'config.json'
    monkeypatch.setattr(api, 'CONFIG_PATH', str(path))
    restart = Mock()
    monkeypatch.setattr(api, '_start_reader', restart)
    with TestClient(api.app) as client:
        response = client.post('/api/config', json={
            'camera_id': '1', 'cam_auto_exposure': '0', 'cam_resolution': '640x480',
        })
        assert response.status_code == 200
        cfg = client.get('/api/config').json()
        assert cfg['camera_id'] == 1
        assert cfg['cam_auto_exposure'] is False
    restart.assert_called_once_with(1, 640, 480, restart=True)
    assert list(tmp_path.iterdir()) == [path]


def test_pusher_uses_frame_api_without_opening_device(monkeypatch):
    jpeg = cv2.imencode('.jpg', np.zeros((16, 32, 3), np.uint8))[1].tobytes()
    monkeypatch.setenv('FRAME_API_URL', 'http://edge-gauge:8765/api/frame.jpg')
    from io import BytesIO
    monkeypatch.setattr(push_readings.urllib.request, 'urlopen', Mock(return_value=BytesIO(jpeg)))
    capture = Mock(side_effect=AssertionError('unexpected camera open'))
    monkeypatch.setattr(push_readings.cv2, 'VideoCapture', capture)
    assert push_readings.capture_frame(1).shape == (16, 32, 3)
    capture.assert_not_called()


def test_unsupported_resolution_does_not_save_or_start_reader(tmp_path, monkeypatch):
    path = tmp_path / 'config.json'
    path.write_text('{"camera_id": 1, "cam_resolution": "160x120"}')
    original = path.read_bytes()
    monkeypatch.setattr(api, 'CONFIG_PATH', str(path))
    monkeypatch.setattr(api, 'list_capture_sizes', lambda camera_id: [(160, 120)])
    restart = Mock()
    monkeypatch.setattr(api, '_start_reader', restart)
    with TestClient(api.app) as client:
        for endpoint in ('/api/config', '/api/camera/reconfigure'):
            response = client.post(endpoint, json={'cam_resolution': '640x480'})
            assert response.status_code == 422
            assert '160x120' in response.json()['detail']
    assert path.read_bytes() == original
    restart.assert_not_called()


def test_save_waits_for_camera_readback(tmp_path, monkeypatch):
    path = tmp_path / 'config.json'
    path.write_text('{"camera_id": 1, "cam_resolution": "160x120"}')
    monkeypatch.setattr(api, 'CONFIG_PATH', str(path))
    monkeypatch.setattr(api, 'list_capture_sizes', lambda camera_id: [(160, 120)])
    status = {'state': 'opening', 'error': None, 'camera_id': 1}
    monkeypatch.setattr(api, '_camera_status', status)
    monkeypatch.setattr(api, '_start_reader', Mock())
    def complete_open(delay):
        status.update(state='running', width=160, height=120,
                      controls={'contrast': {'value': 17}})
    monkeypatch.setattr(api.time, 'sleep', complete_open)
    with TestClient(api.app) as client:
        result = client.post('/api/config', json={'cam_contrast': 17}).json()
    assert result['status'] == 'ok' and result['ok'] is True
    assert result['camera']['controls']['contrast']['value'] == 17
