# DayanVPN container image

The upstream repository included a headless core container. This fork retains the Dockerfile and core build context, but automatic GHCR publishing is disabled until DayanVPN has its own repository, image namespace, and release pipeline.

To build locally from the repository root:

```bash
docker build -t dayanvpn:local .
```

Do not pull the upstream `armanlife/arman-vpn-client` image and treat it as a DayanVPN build.
