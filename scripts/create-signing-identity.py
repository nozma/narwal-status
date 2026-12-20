"""One-time local setup. Never write private key material to a file or an argument."""
import os
import subprocess
import sys

NAME = "Narwal Status Local Signing"
SECURITY = "/usr/bin/security"


def main():
    check = subprocess.run([SECURITY, "find-certificate", "-c", NAME], capture_output=True)
    if check.returncode != 44:  # errSecItemNotFound
        sys.exit("同名の証明書があるか、キーチェーンを確認できません。新規作成を中止しました。")

    # The key and certificate share a private pipe. security import reads st_size
    # before reading, so fill its input pipe completely before starting it.
    pem = subprocess.check_output([
        "/usr/bin/openssl", "req", "-batch", "-newkey", "rsa:3072", "-nodes",
        "-x509", "-sha256", "-days", "1825", "-subj", "/CN=" + NAME,
        "-addext", "basicConstraints=critical,CA:FALSE",
        "-addext", "keyUsage=critical,digitalSignature",
        "-addext", "extendedKeyUsage=critical,codeSigning",
        "-keyout", "/dev/stdout",
    ], stderr=subprocess.DEVNULL)
    if pem.count(b"PRIVATE KEY-----") != 2 or pem.count(b"---BEGIN CERTIFICATE---") != 1:
        sys.exit("鍵と証明書を生成できませんでした。")
    reader, writer = os.pipe()
    try:
        with os.fdopen(writer, "wb") as stream:
            stream.write(pem)
        if os.fstat(reader).st_size != len(pem):
            sys.exit("署名用データを転送できませんでした。")
        # Non-exportable key. No trust-store changes or unrestricted app access.
        subprocess.run([SECURITY, "import", "/dev/stdin", "-f", "pemseq", "-x"],
                       stdin=reader, check=True)
    finally:
        os.close(reader)


if __name__ == "__main__":
    main()
