Lucent runtime fork of https://github.com/superuser404notfound/AetherEngine at 61250c9f9fe1624d4ac4b2d069fb0bdaca2cc213. See LICENSE.

2026-12-20: Package.swift omits unrelated products and targets. AetherEngine.swift enables opt-in paused native video grace on tvOS, retaining PiP policy and expiration cleanup.

2026-12-22: Lucent exposes resident segment still extraction in AetherEngine+HeldPicture.swift. FrameDecodeContext.swift rejects unconverted Dolby Vision stills when metadata is unavailable.
