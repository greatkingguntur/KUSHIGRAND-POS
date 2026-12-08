# Marketplace outbox capability enforcement

The outbox enforces verified partner support at two boundaries:

1. Before insert, a database trigger checks that the exact active restaurant/outlet has a verified capability for the requested status, item-availability or store-availability command. Unsupported commands are rejected instead of appearing as queued work.
2. At claim time, the service-role worker query independently checks the same outlet/capability relationship before leasing the command.

This defense-in-depth check prevents UI controls, RPC changes or another trusted producer from bypassing the capability registry. A disconnected or paused outlet cannot enqueue or lease partner commands. Capability records are populated only by the trusted verification service after partner onboarding and certification.

No provider-specific HTTP behavior is implemented by these database checks. The worker still needs an approved adapter with the partner's documented authentication, payloads, idempotency and response semantics.