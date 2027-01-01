// Signs for a web server that must not see the TLS key.
//
//	caddy-key KEYFILE SOCKET
//
// One connection, one signature: a byte with the number of the hash, the digest, then the
// signature comes back. Who may open the socket decides who may ask.
package main

import (
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"io"
	"log"
	"net"
	"os"
	"time"
)

func main() {
	log.SetFlags(0)
	text, err := os.ReadFile(os.Args[1])
	if err != nil {
		log.Fatal(err)
	}
	block, _ := pem.Decode(text)
	if block == nil {
		log.Fatal("no PEM in the key file")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		log.Fatal(err)
	}
	key := parsed.(crypto.Signer)
	// The socket of an earlier run stays behind and would block the address.
	if err := os.Remove(os.Args[2]); err != nil && !errors.Is(err, os.ErrNotExist) {
		log.Fatal(err)
	}
	listener, err := net.Listen("unix", os.Args[2])
	if err != nil {
		log.Fatal(err)
	}
	if err := os.Chmod(os.Args[2], 0o660); err != nil {
		log.Fatal(err)
	}
	for {
		conn, err := listener.Accept()
		if err != nil {
			log.Fatal(err)
		}
		go func() {
			defer conn.Close()
			conn.SetDeadline(time.Now().Add(5 * time.Second))
			var request [65]byte
			n, err := io.ReadFull(conn, request[:1])
			hash := crypto.Hash(request[0])
			// Only the hashes of TLS 1.3. Everything else is refused, above all "no hash".
			if err != nil || n != 1 || hash != crypto.SHA256 && hash != crypto.SHA384 && hash != crypto.SHA512 {
				return
			}
			digest := request[1 : 1+hash.Size()]
			if _, err := io.ReadFull(conn, digest); err != nil {
				return
			}
			var options crypto.SignerOpts = hash
			if _, ok := key.Public().(*rsa.PublicKey); ok {
				options = &rsa.PSSOptions{SaltLength: rsa.PSSSaltLengthEqualsHash, Hash: hash}
			}
			signature, err := key.Sign(rand.Reader, digest, options)
			if err != nil {
				log.Print(err)
				return
			}
			conn.Write(signature)
		}()
	}
}
