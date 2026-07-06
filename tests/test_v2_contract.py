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


class V2BackendContractTests(unittest.TestCase):
    def test_backend_declares_fixed_dual_asr_stack(self):
        from models_manager import DUAL_ASR_VARIANTS, ModelVariant

        self.assertEqual(
            DUAL_ASR_VARIANTS,
            (ModelVariant.WHISPER_LARGE_V3, ModelVariant.V3_E2E_RNNT),
        )

    def test_llm_postprocessor_falls_back_to_gigaam_when_disabled(self):
        from postprocessor import PostprocessorSettings, TranscriptPostprocessor

        settings = PostprocessorSettings(enabled=False)
        result = TranscriptPostprocessor(settings).merge(
            gigaam_text="привет это comfy ui тест",
            whisper_text="Привет, это ComfyUI тест.",
        )

        self.assertEqual(result.text, "привет это comfy ui тест")
        self.assertFalse(result.used_llm)
        self.assertIsNone(result.error)

    def test_llm_postprocessor_reports_connection_failure(self):
        from postprocessor import PostprocessorSettings, TranscriptPostprocessor

        settings = PostprocessorSettings(
            enabled=True,
            endpoint="http://127.0.0.1:9/v1/chat/completions",
            model="gpt-5.4-nano",
            timeout_sec=0.2,
        )
        result = TranscriptPostprocessor(settings).merge(
            gigaam_text="гигаам текст",
            whisper_text="whisper text",
        )

        self.assertEqual(result.text, "гигаам текст")
        self.assertFalse(result.used_llm)
        self.assertIsNotNone(result.error)

    def test_llm_postprocessor_strips_thinking_tags(self):
        from postprocessor import TranscriptPostprocessor

        result = TranscriptPostprocessor._clean_response(
            "<think>черновое рассуждение</think>\nФинальный текст."
        )

        self.assertEqual(result, "Финальный текст.")

    def test_openai_responses_payload_uses_api_key_and_token_cap(self):
        from postprocessor import PostprocessorSettings, TranscriptPostprocessor

        captured = {}

        class FakeResponse:
            def __enter__(self):
                return self

            def __exit__(self, exc_type, exc, tb):
                return False

            def read(self):
                return json.dumps({"output_text": "Итоговый текст."}).encode("utf-8")

        def fake_urlopen(req, timeout):
            captured["timeout"] = timeout
            captured["auth"] = req.headers.get("Authorization")
            captured["body"] = json.loads(req.data.decode("utf-8"))
            return FakeResponse()

        settings = PostprocessorSettings(
            enabled=True,
            endpoint="https://api.openai.com/v1/responses",
            model="gpt-5.4-nano",
            api_key="test-key",
            max_output_tokens=220,
        )

        with patch("postprocessor.request.urlopen", fake_urlopen):
            result = TranscriptPostprocessor(settings).merge(
                gigaam_text="текст гигаам",
                whisper_text="text whisper",
            )

        self.assertEqual(result.text, "Итоговый текст.")
        self.assertTrue(result.used_llm)
        self.assertEqual(captured["auth"], "Bearer test-key")
        self.assertEqual(captured["body"]["max_output_tokens"], 220)
        self.assertEqual(captured["body"]["model"], "gpt-5.4-nano")
        self.assertIn("input", captured["body"])

    def test_openai_transcribe_mode_posts_audio_to_transcription_endpoint(self):
        from postprocessor import PostprocessorSettings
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
                return json.dumps({"text": "Cloud transcript"}).encode("utf-8")

        def fake_urlopen(req, timeout):
            captured["url"] = req.full_url
            captured["auth"] = req.headers.get("Authorization")
            captured["body"] = req.data
            return FakeResponse()

        settings = PostprocessorSettings(enabled=False, api_key="test-key")

        with tempfile.NamedTemporaryFile(suffix=".wav") as audio_file:
            import numpy as np
            import soundfile as sf

            samples = np.zeros(16000, dtype=np.float32)
            sf.write(audio_file.name, samples, 16000)

            with patch("transcriber.request.urlopen", fake_urlopen):
                result = Transcriber(EmptyModelsManager()).transcribe_file(
                    audio_file.name,
                    postprocessor_settings=settings,
                    asr_mode="openai",
                )

        self.assertEqual(result["text"], "Cloud transcript.")
        self.assertEqual(result["asr_mode"], "openai")
        self.assertEqual(captured["url"], "https://api.openai.com/v1/audio/transcriptions")
        self.assertEqual(captured["auth"], "Bearer test-key")
        self.assertIn(b'name="model"', captured["body"])
        self.assertIn(b"gpt-4o-transcribe", captured["body"])


class V2SwiftContractTests(unittest.TestCase):
    def test_swift_settings_expose_llm_prompt_not_asr_picker(self):
        settings_view = (ROOT / "swift/Transcriber/Sources/UI/SettingsView.swift").read_text()
        app_state = (ROOT / "swift/Transcriber/Sources/App/AppState.swift").read_text()
        app_delegate = (ROOT / "swift/Transcriber/Sources/App/AppDelegate.swift").read_text()
        service = (ROOT / "swift/Transcriber/Sources/Services/TranscriptionService.swift").read_text()
        keychain = (ROOT / "swift/Transcriber/Sources/Services/KeychainService.swift").read_text()

        self.assertIn("llmPostprocessorEnabled", app_state)
        self.assertIn("llmPostprocessorStatus", app_state)
        self.assertIn("llmPostprocessorAPIKey", app_state)
        self.assertNotIn("UserDefaults.standard.set(llmPostprocessorAPIKey", app_state)
        self.assertIn("llmPostprocessorPrompt", app_state)
        self.assertIn("GPT-5.4 nano", settings_view)
        self.assertIn("gpt-5.4-nano", settings_view)
        self.assertIn("GPT-4o Transcribe", settings_view)
        self.assertIn("openai", settings_view)
        self.assertIn("https://api.openai.com/v1/responses", settings_view)
        self.assertNotIn('savedModel == "gpt-5.4-nano"', app_state)
        self.assertIn("llm_api_key", service)
        self.assertIn("llm_prompt", service)
        self.assertIn("llmHealthCheck", service)
        self.assertIn("PYTHONDONTWRITEBYTECODE", app_delegate)
        self.assertIn("SecItemAdd", keychain)
        self.assertIn("Whisper + GigaAM", settings_view)
        self.assertNotIn("ModelRowView", settings_view)
        self.assertNotIn("activeModelID", settings_view)


if __name__ == "__main__":
    unittest.main()
