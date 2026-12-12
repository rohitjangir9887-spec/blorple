# NVIDIA NIM Android fork

In **Set up a model → NVIDIA NIM**, enter your own NVIDIA key. The secure
provider registry holds the key; it is not compiled into or shipped with the
APK. Fetching the catalog verifies connectivity, not account eligibility.
Start a chat to verify your key. Strict Offline blocks this cloud provider.

The model picker displays supported chat entries returned by NVIDIA and a
NVIDIA NIM Auto option. /v1/models also includes models for other endpoints;
not every ID is a chat model, and grants and quotas vary by key. Auto first
tries Nemotron Lightning for text and Super VL for images. It may try two
compatible alternatives before any response is shown. It never sends images
to a text-only model, retries an invalid key, or switches after output begins.
The list of known capabilities is conservative. The NVIDIA cloud adapter uses Blorple’s existing permission-checked tool
loop without sending native tool schemas. It permits calculator, search,
public page reading, Wikipedia and arXiv on Android when enabled.
The embedded browser chat uses calculator and search tools only when the app
owner configured those tools to Auto-run; it never bypasses Ask or Disabled
settings and does not fetch arbitrary URL targets. The marketing site remains separate. Audio/video are not implemented. Simple greetings are answered
briefly on-device and reasoning tokens are excluded from chat output.

The dedicated Ollama route is off by default in this fork build; local models
and existing other providers stay available. Existing chats are not rewritten.
Select a different model for a chat that previously used Ollama.
The preview workflow builds only ARM64 and uses existing resource shrinking,
without downsampling images or changing motion. The preview installs with a
separate application ID; it does not replace the official Blorple installation.
Its Android signing is for engineering tests, not production.

Sources: https://integrate.api.nvidia.com/v1/models and
https://docs.api.nvidia.com/nim/reference/llm-apis.
