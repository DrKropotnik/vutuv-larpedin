# PDF signing test fixture

**TEST ONLY.** This RSA-2048 key and self-signed certificate exist solely for
the test suite (`Vutuv.PdfSignTest` and the controller signing paths). They are
synthetic, have no protection, and must never be used by an installation.

A real installation generates its RSA-4096 key pair with
`scripts/pdf_signing/generate_cert.sh` (see `docs/DEVELOPERS.md`).
