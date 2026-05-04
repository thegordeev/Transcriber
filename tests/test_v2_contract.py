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

        self.assertEqual(result, "привет это comfy ui тест")


class V2SwiftContractTests(unittest.TestCase):
    def test_swift_settings_expose_llm_prompt_not_asr_picker(self):
        settings_view = (ROOT / "swift/Transcriber/Sources/UI/SettingsView.swift").read_text()
        app_state = (ROOT / "swift/Transcriber/Sources/App/AppState.swift").read_text()
        service = (ROOT / "swift/Transcriber/Sources/Services/TranscriptionService.swift").read_text()

        self.assertIn("llmPostprocessorEnabled", app_state)
        self.assertIn("llmPostprocessorPrompt", app_state)
        self.assertIn("llm_prompt", service)
        self.assertIn("Whisper large-v3 + GigaAM v3 E2E RNNT", settings_view)
        self.assertNotIn("ModelRowView", settings_view)
        self.assertNotIn("activeModelID", settings_view)


if __name__ == "__main__":
    unittest.main()
