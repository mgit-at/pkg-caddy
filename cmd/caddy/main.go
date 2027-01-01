// Caddy with one more module: it asks caddy-key for each handshake and never sees the TLS key.
//
//	tls {
//		get_certificate mgit_key_service CERTFILE SOCKET
//	}
package main

import (
	"context"
	"crypto"
	"crypto/tls"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"io"
	"net"
	"os"
	"time"

	"github.com/caddyserver/caddy/v2"
	"github.com/caddyserver/caddy/v2/caddyconfig/caddyfile"
	caddycmd "github.com/caddyserver/caddy/v2/cmd"
	_ "github.com/caddyserver/caddy/v2/modules/standard"
)

type Signer struct {
	Certificate string `json:"certificate"`
	Socket      string `json:"socket"`
	loaded      *tls.Certificate
}

func (Signer) CaddyModule() caddy.ModuleInfo {
	return caddy.ModuleInfo{ID: "tls.get_certificate.mgit_key_service", New: func() caddy.Module { return new(Signer) }}
}

func (s *Signer) UnmarshalCaddyfile(d *caddyfile.Dispenser) error {
	d.Next()
	if !d.Args(&s.Certificate, &s.Socket) {
		return d.ArgErr()
	}
	return nil
}

func (s *Signer) Provision(caddy.Context) error {
	text, err := os.ReadFile(s.Certificate)
	if err != nil {
		return err
	}
	chain := &tls.Certificate{}
	for block, rest := pem.Decode(text); block != nil; block, rest = pem.Decode(rest) {
		chain.Certificate = append(chain.Certificate, block.Bytes)
	}
	if len(chain.Certificate) == 0 {
		return errors.New("no certificate in " + s.Certificate)
	}
	if chain.Leaf, err = x509.ParseCertificate(chain.Certificate[0]); err != nil {
		return err
	}
	chain.PrivateKey = remote{chain.Leaf.PublicKey, s.Socket}
	s.loaded = chain
	return nil
}

func (s *Signer) GetCertificate(context.Context, *tls.ClientHelloInfo) (*tls.Certificate, error) {
	return s.loaded, nil
}

// remote is a private key whose secret part is somewhere else.
type remote struct {
	public crypto.PublicKey
	socket string
}

func (r remote) Public() crypto.PublicKey { return r.public }

func (r remote) Sign(_ io.Reader, digest []byte, options crypto.SignerOpts) ([]byte, error) {
	conn, err := net.DialTimeout("unix", r.socket, 5*time.Second)
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := conn.Write(append([]byte{byte(options.HashFunc())}, digest...)); err != nil {
		return nil, err
	}
	signature, err := io.ReadAll(conn)
	if err == nil && len(signature) == 0 {
		err = errors.New("the key service refused")
	}
	return signature, err
}

func main() {
	caddy.RegisterModule(Signer{})
	caddycmd.Main()
}
