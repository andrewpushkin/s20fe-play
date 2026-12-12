#!/usr/bin/env python3
"""Turn the release signing key (an OpenSSH ed25519 key) into an OpenPGP key, for apt.

apt only checks OpenPGP signatures, while releases are signed with an SSH key
(RELEASE_SIGNING_KEY). Both are ed25519 keys, so this writes the same key material
as an OpenPGP key. The creation time is fixed, so every run gives the same key and
fingerprint: CI makes the signing key from the secret it already has, and phones
trust the public half (keys/apt-signing.asc).

  ssh-to-openpgp.py --secret < release-signing     armored secret key (for gpg --import)
  ssh-to-openpgp.py --public < release-signing     armored public key (keys/apt-signing.asc)

Needs python3-cryptography.
"""
import base64
import hashlib
import struct
import sys

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

CREATED = 1765238400            # 2025-12-09 00:00:00 UTC; never change: it is part of the fingerprint
UID = b"s20fe-play apt repository (release signing key)"
EDDSA = 22                       # EdDSA (legacy), what gpg uses for ed25519
ED25519_OID = bytes.fromhex("2b06010401da470f01")
SHA512 = 10


def mpi(b: bytes) -> bytes:
    b = b.lstrip(b"\0")
    bits = (len(b) - 1) * 8 + b[0].bit_length() if b else 0
    return struct.pack(">H", bits) + b


def packet(tag: int, body: bytes) -> bytes:
    n = len(body)
    if n < 192:
        hdr = bytes([n])
    elif n < 8384:
        n -= 192
        hdr = bytes([(n >> 8) + 192, n & 0xFF])
    else:
        hdr = b"\xff" + struct.pack(">I", n)
    return bytes([0xC0 | tag]) + hdr + body


def subpacket(typ: int, data: bytes) -> bytes:
    return bytes([len(data) + 1, typ]) + data


def crc24(data: bytes) -> int:
    crc = 0xB704CE
    for c in data:
        crc ^= c << 16
        for _ in range(8):
            crc <<= 1
            if crc & 0x1000000:
                crc ^= 0x1864CFB
    return crc & 0xFFFFFF


def armor(kind: str, data: bytes) -> str:
    b = base64.b64encode(data).decode()
    lines = [b[i:i + 64] for i in range(0, len(b), 64)]
    crc = base64.b64encode(struct.pack(">I", crc24(data))[1:]).decode()
    return "\n".join([f"-----BEGIN PGP {kind} KEY BLOCK-----", ""] + lines + ["=" + crc, f"-----END PGP {kind} KEY BLOCK-----", ""])


def main() -> None:
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode not in ("--secret", "--public"):
        sys.exit(__doc__)
    key = serialization.load_ssh_private_key(sys.stdin.buffer.read(), password=None)
    if not isinstance(key, Ed25519PrivateKey):
        sys.exit("ssh-to-openpgp: not an ed25519 key")
    seed = key.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption())
    pub = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)

    pubbody = (bytes([4]) + struct.pack(">I", CREATED) + bytes([EDDSA, len(ED25519_OID)]) + ED25519_OID
               + mpi(b"\x40" + pub))
    fpr = hashlib.sha1(b"\x99" + struct.pack(">H", len(pubbody)) + pubbody).digest()

    # self-signature: positive certification of the user ID, flags certify + sign
    hashed = (subpacket(2, struct.pack(">I", CREATED)) + subpacket(27, b"\x03")
              + subpacket(21, bytes([SHA512, 8])) + subpacket(33, b"\x04" + fpr))
    sighead = bytes([4, 0x13, EDDSA, SHA512]) + struct.pack(">H", len(hashed)) + hashed
    h = hashlib.sha512()
    h.update(b"\x99" + struct.pack(">H", len(pubbody)) + pubbody)
    h.update(b"\xb4" + struct.pack(">I", len(UID)) + UID)
    h.update(sighead + b"\x04\xff" + struct.pack(">I", len(sighead)))
    digest = h.digest()
    sig = key.sign(digest)
    unhashed = subpacket(16, fpr[-8:])
    sigbody = sighead + struct.pack(">H", len(unhashed)) + unhashed + digest[:2] + mpi(sig[:32]) + mpi(sig[32:])

    if mode == "--secret":
        secret = mpi(seed)
        keypkt = packet(5, pubbody + b"\x00" + secret + struct.pack(">H", sum(secret) & 0xFFFF))
        kind = "PRIVATE"
    else:
        keypkt = packet(6, pubbody)
        kind = "PUBLIC"
    sys.stdout.write(armor(kind, keypkt + packet(13, UID) + packet(2, sigbody)))


if __name__ == "__main__":
    main()
