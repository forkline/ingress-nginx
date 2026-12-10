//go:build unix

/*
Copyright 2026 The Kubernetes Authors.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
*/

package nginx

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestPrepareConfigurationSocketDir(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "configuration")
	for range 2 {
		if err := prepareConfigurationSocketDir(dir); err != nil {
			t.Fatal(err)
		}
	}
	info, err := os.Stat(dir)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o700 {
		t.Fatalf("configuration directory permissions: %o", info.Mode().Perm())
	}
	link := filepath.Join(root, "link")
	if err := os.Symlink(dir, link); err != nil {
		t.Fatal(err)
	}
	if err := prepareConfigurationSocketDir(link); err == nil {
		t.Fatal("accepted a symlink as the socket directory")
	}
	if err := os.Chmod(dir, 0o750); err != nil {
		t.Fatal(err)
	}
	if err := prepareConfigurationSocketDir(dir); err == nil {
		t.Fatal("accepted a socket directory accessible to the group")
	}
	if err := os.Chmod(root, 0o775); err != nil {
		t.Fatal(err)
	}
	if err := prepareConfigurationSocketDir(filepath.Join(root, "unsafe")); err == nil {
		t.Fatal("accepted a socket directory under a group-writable parent")
	}
}

func TestRemoveStaleConfigurationSocket(t *testing.T) {
	dir, err := os.MkdirTemp("", "ingress-stale-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "socket")
	if err := removeStaleConfigurationSocket(path); err != nil {
		t.Fatal(err)
	}
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	listener.SetUnlinkOnClose(false)
	if err := removeStaleConfigurationSocket(path); err == nil {
		t.Fatal("removed a live listener")
	}
	if err := listener.Close(); err != nil {
		t.Fatal(err)
	}
	if err := removeStaleConfigurationSocket(path); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(path); !os.IsNotExist(err) {
		t.Fatalf("stale socket was not removed: %v", err)
	}
	if err := os.WriteFile(path, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := removeStaleConfigurationSocket(path); err == nil {
		t.Fatal("removed a non-socket file")
	}
}

func configurationTLSFixture(t *testing.T) (string, *tls.Config) {
	t.Helper()
	root, err := os.MkdirTemp("", "ingress-tls-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	dir := filepath.Join(root, "cfg")
	if err := PrepareConfigurationSocketDir(dir); err != nil {
		t.Fatal(err)
	}
	cert, err := tls.LoadX509KeyPair(filepath.Join(dir, "server.crt"), filepath.Join(dir, "server.key"))
	if err != nil {
		t.Fatal(err)
	}
	ca, err := os.ReadFile(filepath.Join(dir, "ca.crt"))
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(ca) {
		t.Fatal("could not load configuration CA")
	}
	for _, name := range []string{"server.key", "client.key"} {
		info, err := os.Stat(filepath.Join(dir, name))
		if err != nil {
			t.Fatal(err)
		}
		if info.Mode().Perm() != 0o600 {
			t.Fatalf("%s permissions: %o", name, info.Mode().Perm())
		}
	}
	return dir, &tls.Config{
		Certificates: []tls.Certificate{cert}, ClientCAs: roots, ClientAuth: tls.RequireAndVerifyClientCert, MinVersion: tls.VersionTLS13,
	}
}

func TestConfigurationHTTPClient(t *testing.T) {
	dir, tlsConfig := configurationTLSFixture(t)
	listener, err := tls.Listen("unix", filepath.Join(dir, filepath.Base(ConfigurationHTTPSocket)), tlsConfig)
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if got := r.Header.Get("X-Ingress-Nginx-Configuration-Token"); got != "" {
			t.Error("request contains a configuration credential")
		}
		switch r.URL.Path {
		case "/configuration/backends":
			if r.Method == http.MethodPost {
				data, err := io.ReadAll(r.Body)
				if err != nil || string(data) != "[]" || r.Header.Get("Content-Type") != "application/json" {
					t.Error("unexpected request body or content type")
				}
				w.WriteHeader(http.StatusCreated)
				return
			}
			if _, err := io.WriteString(w, "[]"); err != nil {
				t.Error(err)
			}
		case "/configuration/certs":
			http.Redirect(w, r, "/configuration/unexpected", http.StatusFound)
		default:
			t.Error("unexpected request to configuration socket")
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	_ = server.Listener.Close()
	server.Listener = listener
	server.Start()
	defer server.Close()

	path := filepath.Join(dir, filepath.Base(ConfigurationHTTPSocket))
	unauthenticated := &http.Client{
		Transport: &http.Transport{
			TLSClientConfig: &tls.Config{RootCAs: tlsConfig.ClientCAs, MinVersion: tls.VersionTLS13},
			DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
				return (&net.Dialer{}).DialContext(ctx, "unix", path)
			},
		},
		Timeout: time.Second,
	}
	res, err := unauthenticated.Get("https://localhost/configuration/backends")
	if err == nil {
		_ = res.Body.Close()
		t.Fatal("server accepted a client without a certificate")
	}
	otherDir, _ := configurationTLSFixture(t)
	if conn, err := dialConfigurationTLS(t.Context(), net.Dialer{}, path, otherDir); err == nil {
		_ = conn.Close()
		t.Fatal("client accepted a server outside its configuration CA")
	}

	client := NewConfigurationClient(dir)
	status, body, err := client.Get("/configuration/backends")
	if err != nil || status != http.StatusOK || string(body) != "[]" {
		t.Fatalf("GET returned status %d, body %q, error %v", status, body, err)
	}
	status, _, err = client.Post("/configuration/backends", []string{})
	if err != nil || status != http.StatusCreated {
		t.Fatalf("POST returned status %d, error %v", status, err)
	}
	status, _, err = client.Get("/configuration/certs?hostname=test.example")
	if err != nil || status != http.StatusFound {
		t.Fatalf("redirect returned status %d, error %v", status, err)
	}
	if _, _, err := client.Get("/healthz"); err == nil {
		t.Fatal("accepted a status endpoint on the configuration client")
	}
	if _, _, err := client.Post("/configuration/backends", make(chan int)); err == nil {
		t.Fatal("accepted an unencodable payload")
	}
	if _, _, err := NewConfigurationClient(t.TempDir()).Get("/configuration/backends"); err == nil {
		t.Fatal("request succeeded without a Unix socket")
	}
}

func TestConfigurationStreamClient(t *testing.T) {
	for _, ack := range []string{"OK\n", "NO\n", ""} {
		t.Run(fmt.Sprintf("ack_%q", ack), func(t *testing.T) {
			dir, tlsConfig := configurationTLSFixture(t)
			path := filepath.Join(dir, filepath.Base(ConfigurationStreamSocket))
			listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			if err := listener.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
				t.Fatal(err)
			}
			done := make(chan error, 1)
			go func() {
				raw, err := listener.AcceptUnix()
				if err != nil {
					done <- err
					return
				}
				conn := tls.Server(raw, tlsConfig)
				defer conn.Close()
				if err := conn.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
					done <- err
					return
				}
				var frame [4]byte
				if _, err := io.ReadFull(conn, frame[:]); err != nil {
					done <- err
					return
				}
				if string(frame[:]) != "[]\r\n" {
					done <- fmt.Errorf("invalid stream frame %q", frame)
					return
				}
				_, err = conn.Write([]byte(ack))
				done <- err
			}()
			err = NewConfigurationClient(dir).UpdateStream([]byte("[]"))
			if (err == nil) != (ack == "OK\n") {
				t.Errorf("unexpected result: %v", err)
			}
			if err := <-done; err != nil {
				t.Fatal(err)
			}
		})
	}
	if err := NewConfigurationClient(t.TempDir()).UpdateStream([]byte("[]")); err == nil {
		t.Fatal("stream update succeeded without a Unix socket")
	}
}
