
import argparse
import hashlib
import secrets
import wave

import serial

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.exceptions import InvalidTag


BLOCK_SAMPLES = 256
PCM_BYTES = 512
PACKET_BYTES = 560
ACK = b"\xA5"


def read_exact(port, count):
    result = bytearray()

    while len(result) < count:
        chunk = port.read(count - len(result))

        if not chunk:
            raise TimeoutError(
                f"Expected {count} bytes, got {len(result)}"
            )

        result.extend(chunk)

    return bytes(result)


def decrypt_packet(packet, key, expected_sequence):
    if len(packet) != PACKET_BYTES:
        raise ValueError("Invalid packet size")

    # 32-byte authenticated header.
    aad = packet[:32]

    # 512-byte ciphertext + 16-byte tag.
    ciphertext_and_tag = packet[32:]

    sequence = int.from_bytes(aad[0:8], "big")

    if sequence != expected_sequence:
        raise ValueError(
            f"Unexpected packet sequence: {sequence}"
        )

    sample_rate = int.from_bytes(aad[8:12], "big")
    channels = aad[12]
    bits_per_sample = aad[13]

    if (sample_rate, channels, bits_per_sample) != (
        44100, 2, 16
    ):
        raise ValueError("Unexpected audio format")

    a = aad[14]
    b = aad[15]

    if not (a & 1):
        raise ValueError("Invalid affine multiplier")

    nonce = (
        b"\x00" * 4
        + sequence.to_bytes(8, "big")
    )

    aesgcm = AESGCM(key)

    # Authenticates first, then returns decrypted bytes.
    scrambled = aesgcm.decrypt(
        nonce,
        ciphertext_and_tag,
        aad
    )

    if len(scrambled) != PCM_BYTES:
        raise ValueError("Wrong decrypted payload size")

    # Reverse affine permutation and restore WAV byte order.
    recovered = bytearray(PCM_BYTES)

    for i in range(BLOCK_SAMPLES):
        original_index = (a * i + b) & 0xFF

        recovered[2 * original_index] = (
            scrambled[2 * i + 1]
        )

        recovered[2 * original_index + 1] = (
            scrambled[2 * i]
        )

    return bytes(recovered)


def test_tampering(packet, session_key, sequence):
    """
    Verify that modifying an authenticated packet
    causes AES-GCM authentication to fail.
    """

    positions = {
        16: "Authenticated metadata",
        32: "Encrypted audio",
        559: "Authentication tag",
    }

    for position, description in positions.items():
        tampered = bytearray(packet)

        # Flip one bit without changing packet length.
        tampered[position] ^= 0x01

        try:
            decrypt_packet(
                bytes(tampered),
                session_key,
                sequence
            )

        except InvalidTag:
            print(
                f"PASS: {description} tampering rejected "
                f"(byte {position})"
            )

        else:
            raise AssertionError(
                f"SECURITY FAILURE: Tampering at "
                f"byte {position} was accepted!"
            )


def main():
    parser = argparse.ArgumentParser()

    parser.add_argument("--input", required=True)

    parser.add_argument(
        "--output",
        default="recovered_gcm.wav"
    )

    parser.add_argument(
        "--encrypted",
        default="encrypted_packets.bin"
    )

    parser.add_argument("--port", default="COM5")
    parser.add_argument("--baud", type=int, default=921600)

    parser.add_argument(
        "--max-blocks",
        type=int,
        default=None
    )

    args = parser.parse_args()

    # Fresh AES-128 key for this FPGA session.
    session_key = secrets.token_bytes(16)

    source_hash = hashlib.sha256()
    recovered_hash = hashlib.sha256()

    with wave.open(args.input, "rb") as source:

        if (
            source.getnchannels() != 2
            or source.getsampwidth() != 2
            or source.getframerate() != 44100
            or source.getcomptype() != "NONE"
        ):
            raise ValueError(
                "This prototype expects 44.1 kHz "
                "stereo, 16-bit PCM WAV"
            )

        total_blocks = (
            source.getnframes() + 127
        ) // 128

        if args.max_blocks is not None:
            total_blocks = min(
                total_blocks,
                args.max_blocks
            )

        with (
            serial.Serial(
                args.port,
                args.baud,
                timeout=5
            ) as port,
            wave.open(args.output, "wb") as output,
            open(args.encrypted, "wb") as encrypted_file
        ):

            output.setnchannels(2)
            output.setsampwidth(2)
            output.setframerate(44100)

            port.reset_input_buffer()

            # FPGA must be in KEY_LOAD after reset.
            port.write(session_key)
            port.flush()

            acknowledgement = read_exact(port, 1)

            if acknowledgement != ACK:
                raise RuntimeError(
                    "FPGA did not acknowledge session key"
                )

            print("FPGA session initialized")

            for sequence in range(total_blocks):

                # Read 128 stereo frames = 256 samples.
                original = source.readframes(128)

                if not original:
                    break

                padded = original.ljust(
                    PCM_BYTES,
                    b"\x00"
                )

                source_hash.update(original)

                # Send plaintext audio to the FPGA.
                port.write(padded)
                port.flush()

                # Receive the encrypted GCM packet.
                packet = read_exact(
                    port,
                    PACKET_BYTES
                )

                # ------------------------------------
                # SECURITY TAMPERING TEST
                # Only run for the first packet.
                # ------------------------------------
                if sequence == 0:
                    print("\nRunning AES-GCM tampering tests...")

                    test_tampering(
                        packet,
                        session_key,
                        sequence
                    )

                    print(
                        "All tampering tests passed.\n"
                    )

                # Save the original encrypted packet.
                encrypted_file.write(packet)

                # Authenticate and decrypt the unmodified packet.
                recovered = decrypt_packet(
                    packet,
                    session_key,
                    sequence
                )

                # Remove padding from the final block.
                recovered = recovered[:len(original)]

                recovered_hash.update(recovered)
                output.writeframesraw(recovered)

                if recovered != original:
                    raise AssertionError(
                        f"PCM mismatch in block {sequence}"
                    )

                if (
                    (sequence + 1) % 100 == 0
                    or sequence == total_blocks - 1
                ):
                    print(
                        f"Processed {sequence + 1}/"
                        f"{total_blocks} blocks"
                    )

    print(
        "Original PCM SHA-256:",
        source_hash.hexdigest()
    )

    print(
        "Recovered PCM SHA-256:",
        recovered_hash.hexdigest()
    )

    if source_hash.digest() != recovered_hash.digest():
        raise AssertionError(
            "Final PCM hashes differ"
        )

    print("AES-GCM audio round trip verified")


if __name__ == "__main__":
    main()
