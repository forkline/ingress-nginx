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
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

const (
	ConfigurationSocketDir    = "/tmp/nginx/configuration"
	ConfigurationHTTPSocket   = ConfigurationSocketDir + "/http.sock"
	ConfigurationStreamSocket = ConfigurationSocketDir + "/stream.sock"
	configurationTimeout      = 30 * time.Second
)

type ConfigurationClient struct {
	dir        string
	httpClient *http.Client
}

func NewConfigurationClient(dir string) *ConfigurationClient {
	path := filepath.Join(dir, filepath.Base(ConfigurationHTTPSocket))
	dialer := net.Dialer{Timeout: configurationTimeout}
	return &ConfigurationClient{
		dir: dir,
		httpClient: &http.Client{
			Transport: &http.Transport{
				DisableKeepAlives: true,
				DialTLSContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
					return dialConfigurationTLS(ctx, dialer, path, dir)
				},
			},
			CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse },
			Timeout:       configurationTimeout,
		},
	}
}

func PrepareConfigurationSocketDir(dir string) error {
	if err := prepareConfigurationSocketDir(dir); err != nil {
		return err
	}
	for _, name := range []string{filepath.Base(ConfigurationHTTPSocket), filepath.Base(ConfigurationStreamSocket)} {
		if err := removeStaleConfigurationSocket(filepath.Join(dir, name)); err != nil {
			return err
		}
	}
	return generateConfigurationTLS(dir)
}

func removeStaleConfigurationSocket(path string) error {
	info, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSocket == 0 {
		return fmt.Errorf("configuration socket path is not a socket: %s", path)
	}
	conn, err := net.DialTimeout("unix", path, time.Second)
	if err == nil {
		_ = conn.Close()
		return fmt.Errorf("configuration socket is already in use: %s", path)
	}
	if !errors.Is(err, syscall.ECONNREFUSED) {
		return err
	}
	return os.Remove(path)
}

func prepareConfigurationSocketDir(dir string) error {
	parent, err := os.Stat(filepath.Dir(dir))
	if err != nil {
		return err
	}
	uid := os.Geteuid()
	parentStat, ok := parent.Sys().(*syscall.Stat_t)
	if !ok || !parent.IsDir() || (int(parentStat.Uid) != uid && parentStat.Uid != 0) || parent.Mode().Perm()&0o022 != 0 {
		return errors.New("configuration socket parent must be owned by the controller or root and not writable by group or others")
	}
	if err := os.Mkdir(dir, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
		return err
	}
	info, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok || !info.IsDir() || info.Mode().Perm() != 0o700 || int(stat.Uid) != uid {
		return errors.New("configuration socket directory must be owned by the controller with mode 0700")
	}
	return nil
}

func (c *ConfigurationClient) Get(path string) (int, []byte, error) {
	return c.request(http.MethodGet, path, nil)
}

func (c *ConfigurationClient) Post(path string, data any) (int, []byte, error) {
	buf, err := json.Marshal(data)
	if err != nil {
		return 0, nil, err
	}
	return c.request(http.MethodPost, path, bytes.NewReader(buf))
}

func (c *ConfigurationClient) request(method, path string, body io.Reader) (int, []byte, error) {
	if !strings.HasPrefix(path, "/configuration/") {
		return 0, nil, errors.New("invalid configuration request path")
	}
	req, err := http.NewRequestWithContext(context.Background(), method, "https://localhost"+path, body)
	if err != nil {
		return 0, nil, err
	}
	if method == http.MethodPost {
		req.Header.Set("Content-Type", "application/json")
	}
	res, err := c.httpClient.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer res.Body.Close()
	data, err := io.ReadAll(res.Body)
	return res.StatusCode, data, err
}

func (c *ConfigurationClient) UpdateStream(payload []byte) error {
	path := filepath.Join(c.dir, filepath.Base(ConfigurationStreamSocket))
	ctx, cancel := context.WithTimeout(context.Background(), configurationTimeout)
	defer cancel()
	conn, err := dialConfigurationTLS(ctx, net.Dialer{}, path, c.dir)
	if err != nil {
		return err
	}
	defer conn.Close()
	deadline, _ := ctx.Deadline()
	if err := conn.SetDeadline(deadline); err != nil {
		return err
	}
	return writeStreamConfiguration(conn, payload)
}

func writeStreamConfiguration(conn io.ReadWriter, payload []byte) error {
	if _, err := conn.Write(payload); err != nil {
		return err
	}
	if _, err := io.WriteString(conn, "\r\n"); err != nil {
		return err
	}
	var ack [3]byte
	if _, err := io.ReadFull(conn, ack[:]); err != nil {
		return fmt.Errorf("stream configuration acknowledgement: %w", err)
	}
	if string(ack[:]) != "OK\n" {
		return errors.New("stream configuration was not accepted")
	}
	return nil
}
