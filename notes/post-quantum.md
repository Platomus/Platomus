# Post quantum on Platomus

What is post quantum on Platomus today, what is not, and how to check both yourself. Live at
[platomus.com/quantum](https://platomus.com/quantum).

## The connection

TLS 1.3 to `platomus.com` and to the Elysium RPC `rpc.elysium.kinetiq.xyz` negotiates **X25519MLKEM768**, the hybrid of
ML-KEM-768 (NIST FIPS 203) and X25519 that RFC 10024 brings to TLS 1.3. Check it with OpenSSL 3.5 or newer:

```bash
echo | openssl s_client -connect platomus.com:443 -groups X25519MLKEM768 2>&1 | grep 'Negotiated TLS1.3 group'
```

## Sealed notes

A note that opens only with the recipient's reader key. It is sealed in the sender's browser, and Elysium carries only the
sealed bytes. The code is in [pq/](../pq): `hybrid.js` (the group), `seal.js` (the envelope) and `keystore.js` (reader keys).

- **Reader key:** a 1216 byte share (an ML-KEM-768 encapsulation key of 1184 bytes and an X25519 key of 32). A wallet
  publishes it once to the Rfc10024 directory on Elysium,
  [`0x254F8D3BaE3dD4f5eb229ebD415c76C82B94E11F`](https://elysium.kinetiq.xyz/explorer/address/0x254F8D3BaE3dD4f5eb229ebD415c76C82B94E11F).
  That directory is not a Platomus contract.
- **Where the key comes from:** a random 32 byte secret made in the browser, never the wallet key. HKDF-SHA-256 turns it
  into the reader key for an address and a key version. The recovery code (`R10K-...`, 56 characters) is that secret,
  and it opens the same reader keys on platomus.com and on quantumintel.cloud. At rest the secret is kept under
  AES-256-GCM with a key from PBKDF2-SHA-256, 600,000 rounds.
- **The envelope:** one version byte, the 1120 byte server share (an ML-KEM-768 ciphertext of 1088 bytes and an X25519
  share of 32), then the body sealed with AES-256-GCM and a 16 byte tag. The body is padded to a multiple of 64 bytes,
  so an envelope is 1201 to 5233 bytes. A note holds up to 2000 bytes of UTF-8.
- **Bound to where it lives:** the key and the associated data both include a hash of the chain id, the directory
  address, the recipient, the sender and the key version. A note copied to another chain, directory, sender or key version
  fails to open instead of opening wrong.
- **The zero nonce:** every note runs a fresh ML-KEM-768 and X25519 exchange, so every note has its own AES key, and no
  key ever meets a second nonce.
- **What stays public:** the sender, the recipient, the time, and the size rounded up to 64 bytes. Sealing protects what
  a note says, not who sends it. The sender cannot read a note back after sealing it.

Try it locally:

```bash
node tools/seal-roundtrip.mjs "any text"
```

## Signatures

Every Elysium transaction is signed with secp256k1 ECDSA. The chain sets that, not Platomus, and Platomus has no post
quantum signatures. An address that has never signed shows only a hash of its public key; its first signature puts the
public key on chain for good. A large enough quantum computer could derive a private key from a public key. None is
known to exist today.

Check any address, the same rule the site uses:

```bash
node tools/exposure-check.mjs 0xYourAddress
```

`exposed` means nonce above 0, `hidden` means nonce 0 and no code, and `contract` means code that is not an EIP-7702
delegation. A delegated EIP-7702 account still signs with its own key, so it is classed by its nonce.

## Also live

- **Key exposure check** (platomus.com/quantum): paste any address, or check the connected wallet.
- **Elysium exposure board** (platomus.com/quantum): every PLATOMUS holder classed as exposed, hidden or contract,
  rebuilt from the token's own Transfer logs and matched to its total supply.
- **Clan exposure** (each clan profile): every member classed as exposed, hidden or contract.
- **Sealed clan memos** (each clan profile): one note, sealed separately to every member who holds a live reader key.
  Each copy is its own envelope and its own transaction, bound to its recipient, so no envelope can be read by two
  members.
