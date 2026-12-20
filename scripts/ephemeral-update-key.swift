// Prints a throwaway update signing key pair for rehearsals: the private key (the base64 seed
// that Sparkle's tools read with --ed-key-file), then the public key for SUPublicEDKey.
// Never use it for a real release: the real key lives in the release secrets (docs/RELEASING.md).
import CryptoKit
import Foundation

let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString())
print(key.publicKey.rawRepresentation.base64EncodedString())
