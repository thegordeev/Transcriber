import sys
import unittest
from pathlib import Path
from unittest.mock import patch
import json
import tempfile


ROOT = Path(__file__).resolve().parents[1]
BACKEND = ROOT / "backend"
if str(BACKEND) not in sys.path:
    sys.path.insert(0, str(BACKEND))


class V21BackendContractTests(unittest.TestCase):
    def test_asr_modes_map_to_single_models(self):
        from models_manager import ASR_MODE_VARIANTS, ModelVariant

        self.assertEqual(ASR_MODE_VARIANTS["whisper"], (ModelVariant.WHISPER_LARGE_V3,))
        self.assertEqual(ASR_MODE_VARIANTS["gigaam"], (ModelVariant.V3_E2E_RNNT,))
        self.assertEqual(ASR_MODE_VARIANTS["openai"], ())
        self.assertNotIn("dual", ASR_MODE_VARIANTS)

    def test_openai_mode_is_ready_without_local_models(self):
        from models_manager import ModelsManager

        manager = ModelsManager()
        self.assertTrue(manager.is_mode_ready("openai"))
        status = manager.get_status("openai")
        self.assertTrue(status["mode_ready"])

    def test_status_reports_progress_for_tracked_models(self):
        from models_manager import ModelsManager

        manager = ModelsManager()
        status = manager.get_status("whisper")
        model_ids = {m["id"] for m in status["models"]}
        self.assertIn("whisper_large_v3", model_ids)
        self.assertIn("v3_e2e_rnnt", model_ids)
        for m in status["models"]:
            self.assertIn(m["state"], ("not_loaded", "downloading", "loading", "loaded", "error"))
            self.assertGreaterEqual(m["progress"], 0.0)
            self.assertLessEqual(m["progress"], 1.0)

    def test_cleanup_removes_filler_words(self):
        from postprocessor import CleanupSettings, TranscriptCleaner

        settings = CleanupSettings(enabled=True, filler_words=["ну", "короче"])
        result = TranscriptCleaner(settings).clean("ну короче это тест теста")

        self.assertEqual(result, "Это тест теста")

    def test_cleanup_disabled_returns_text_unchanged(self):
        from postprocessor import CleanupSettings, TranscriptCleaner

        settings = CleanupSettings(enabled=False)
        text = "ну это тест"
        self.assertEqual(TranscriptCleaner(settings).clean(text), text)

    def test_openai_transcribe_mode_posts_audio_and_returns_tokens(self):
        from transcriber import Transcriber

        captured = {}

        class EmptyModelsManager:
            def get_loaded_model(self, variant):
                return None

        class FakeResponse:
            def __enter__(self):
                return self

            def __exit__(self, exc_type, exc, tb):
                return False

            def read(self):
                return json.dumps({
                    "text": "Cloud transcript",
                    "usage": {
                        "type": "tokens",
                        "input_tokens": 111,
                        "output_tokens": 22,
                        "total_tokens": 133,
                        "input_token_details": {
                            "audio_tokens": 100,
                            "text_tokens": 11,
                        },
                    },
                }).encode("utf-8")

        def fake_urlopen(req, timeout):
            captured["url"] = req.full_url
            captured["auth"] = req.headers.get("Authorization")
            captured["body"] = req.data
            return FakeResponse()

        with tempfile.NamedTemporaryFile(suffix=".wav") as audio_file:
            import numpy as np
            import soundfile as sf

            samples = np.zeros(16000, dtype=np.float32)
            sf.write(audio_file.name, samples, 16000)

            with patch("transcriber.request.urlopen", fake_urlopen):
                result = Transcriber(EmptyModelsManager()).transcribe_file(
                    audio_file.name,
                    asr_mode="openai",
                    openai_api_key="test-key",
                )

        self.assertEqual(result["text"], "Cloud transcript.")
        self.assertEqual(result["asr_mode"], "openai")
        self.assertEqual(result["tokens_input"], 111)
        self.assertEqual(result["tokens_output"], 22)
        self.assertEqual(result["tokens_total"], 133)
        self.assertEqual(result["tokens_input_audio"], 100)
        self.assertEqual(result["tokens_input_text"], 11)
        self.assertEqual(captured["url"], "https://api.openai.com/v1/audio/transcriptions")
        self.assertEqual(captured["auth"], "Bearer test-key")
        self.assertIn(b'name="model"', captured["body"])
        self.assertIn(b"gpt-4o-transcribe", captured["body"])

    def test_local_mode_requires_loaded_model(self):
        from transcriber import Transcriber

        class EmptyModelsManager:
            def get_loaded_model(self, variant):
                return None

        with self.assertRaises(RuntimeError):
            Transcriber(EmptyModelsManager()).transcribe_file("/nonexistent.wav", asr_mode="whisper")

    def test_server_has_no_llm_endpoints(self):
        server_src = (BACKEND / "server.py").read_text()
        self.assertNotIn("/llm/", server_src)
        self.assertNotIn("llm_enabled", server_src)
        self.assertIn("/models/prepare", server_src)
        self.assertIn("openai_api_key", server_src)


class V21SwiftContractTests(unittest.TestCase):
    def test_swift_settings_have_no_dual_mode_and_no_llm(self):
        settings_view = (ROOT / "swift/Transcriber/Sources/UI/SettingsView.swift").read_text()
        app_state = (ROOT / "swift/Transcriber/Sources/App/AppState.swift").read_text()

        self.assertNotIn("Whisper + GigaAM", settings_view)
        self.assertNotIn('"dual"', settings_view)
        self.assertNotIn("llmPostprocessor", settings_view)
        self.assertNotIn("llmPostprocessorEnabled", app_state)
        self.assertIn("GPT-4o Transcribe", settings_view)
        self.assertIn("openAIAPIKey", app_state)
        self.assertIn("ModelStatusBadge", settings_view)
        self.assertIn("totalTranscriptionTokens", app_state)
        # Миграция сохранённого режима "dual"
        self.assertIn('savedMode == "dual"', app_state)

    def test_swift_escape_hotkey_removed(self):
        hotkey = (ROOT / "swift/Transcriber/Sources/Services/HotkeyManager.swift").read_text()
        app_delegate = (ROOT / "swift/Transcriber/Sources/App/AppDelegate.swift").read_text()

        self.assertNotIn("kVK_Escape", hotkey)
        self.assertNotIn("registerEscape", hotkey)
        self.assertNotIn("onEscape", app_delegate)

    def test_swift_stop_button_cancels_without_transcription(self):
        app_delegate = (ROOT / "swift/Transcriber/Sources/App/AppDelegate.swift").read_text()
        panel = (ROOT / "swift/Transcriber/Sources/UI/RecordingPanelController.swift").read_text()

        self.assertIn("cancelRecording", app_delegate)
        self.assertIn("showCancelled", panel)

    def test_swift_microphone_uses_stable_uid(self):
        recorder = (ROOT / "swift/Transcriber/Sources/Services/AudioRecorder.swift").read_text()
        app_state = (ROOT / "swift/Transcriber/Sources/App/AppState.swift").read_text()

        self.assertIn("kAudioDevicePropertyDeviceUID", recorder)
        self.assertIn("selectedInputDeviceUID", app_state)

    def test_swift_history_and_cost_tracking(self):
        app_state = (ROOT / "swift/Transcriber/Sources/App/AppState.swift").read_text()
        settings_view = (ROOT / "swift/Transcriber/Sources/UI/SettingsView.swift").read_text()
        app_delegate = (ROOT / "swift/Transcriber/Sources/App/AppDelegate.swift").read_text()

        self.assertIn("TranscriptionHistoryEntry", app_state)
        self.assertIn("maxHistoryEntries = 10", app_state)
        self.assertIn("addToHistory", app_state)
        self.assertIn("OpenAITranscribePricing", app_state)
        self.assertIn("totalTranscriptionCostUSD", app_state)
        self.assertIn("HistoryTab", settings_view)
        self.assertIn("addToHistory", app_delegate)

    def test_swift_service_sends_new_contract(self):
        service = (ROOT / "swift/Transcriber/Sources/Services/TranscriptionService.swift").read_text()

        self.assertIn("openai_api_key", service)
        self.assertIn("prepareModels", service)
        self.assertIn("tokens_total", service)
        self.assertNotIn("llm_enabled", service)


if __name__ == "__main__":
    unittest.main()
