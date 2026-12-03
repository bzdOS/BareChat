# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_DECODE_MODULE
# MODULE: guest_decode.py
# purpose: Decode bytes a guest process wrote (utf-8 or a Russian console
#   codepage) without losing a byte; shared by guest_agent and guest_launch,
#   which cannot import each other.
# input: bytes
# output: str
# sideEffects: none
# usedBy: [guest_agent, guest_launch]
# END_GUEST_DECODE_MODULE


# CONTRACT: bytes -> text; utf-8, else cp866 (Russian OEM), else the console's
#   oem codepage, else latin-1; never raises, never drops a byte
def decode_guest_bytes(raw):
    encs = ["utf-8", "cp866"]
    try:
        import locale
        enc = locale.getpreferredencoding(False)
        if enc and enc.lower() not in ("utf-8", "utf8"):
            encs.append(enc)
    except Exception:
        pass
    encs.append("latin-1")
    for enc in encs:
        try:
            return raw.decode(enc)
        except (UnicodeDecodeError, LookupError):
            continue
    return raw.decode("latin-1")
