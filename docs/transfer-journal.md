# Transfer checkpoints

The immutable plan identifies the exact provider, account, folder, and checksum-identified staged originals. Preview writes local intent only. A caller must display and obtain consent for that exact plan before calling approval. A driver must prove it is authorized for that same account and destination. This branch does not acquire OAuth grants, ask for Photos permission, expose an upload command, or start background tasks.

1. **Planned → reserved**: persist the provider's create-only identity. A retry never allocates another after bytes may have been sent.
2. **Reserved → checking**: record uncertainty before sending bytes. After an interruption, consult the destination first and keep the same identity. A verified match skips upload; a trustworthy absence may retry create-only; ambiguity never repeats a write.
3. **Checking → verified**: accept only the approved destination and matching size and SHA-256. Google checks the provider's SHA-256 field; OneDrive only acknowledges a transfer and remains pending unless a separate streaming verifier independently checks remote content.
4. **Checking → conflict**: refuse to overwrite. Neither side deletes anything.

The journal is a versioned atomically replaced JSON file in an app-private directory, without token, signed URL, or source path. One cooperating actor owns the file; the final app must enforce single ownership across processes. The cloud adapters resolve originals only inside the selected private staging root using the matching local receipt, then hash the bytes before sending.

The CI zip is for local/synthetic evaluation only, unsigned and not notarized. It is not a GitHub release or a verified Photos permission experience. Do not use it on your only Photos library.
