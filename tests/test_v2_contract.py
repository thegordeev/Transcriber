import sys
import unittest
from pathlib import Path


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
            model="qwen3:14b",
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


class V2SwiftContractTests(unittest.TestCase):
    def test_swift_settings_expose_llm_prompt_not_asr_picker(self):
        settings_view = (ROOT / "swift/Transcriber/Sources/UI/SettingsView.swift").read_text()
        app_state = (ROOT / "swift/Transcriber/Sources/App/AppState.swift").read_text()
        app_delegate = (ROOT / "swift/Transcriber/Sources/App/AppDelegate.swift").read_text()
        service = (ROOT / "swift/Transcriber/Sources/Services/TranscriptionService.swift").read_text()

        self.assertIn("llmPostprocessorEnabled", app_state)
        self.assertIn("llmPostprocessorStatus", app_state)
        self.assertIn("llmPostprocessorPrompt", app_state)
        self.assertIn("llm_prompt", service)
        self.assertIn("llmHealthCheck", service)
        self.assertIn("PYTHONDONTWRITEBYTECODE", app_delegate)
        self.assertIn("Whisper large-v3 + GigaAM v3 E2E RNNT", settings_view)
        self.assertNotIn("ModelRowView", settings_view)
        self.assertNotIn("activeModelID", settings_view)


if __name__ == "__main__":
    unittest.main()
