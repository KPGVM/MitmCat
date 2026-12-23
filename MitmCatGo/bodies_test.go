package main

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func useBodyDir(t *testing.T, maxBody, maxTotal int64) string {
	t.Helper()
	dir := t.TempDir()
	oldBody, oldTotal := bodies.maxBody, bodies.maxTotal
	bodies.maxBody, bodies.maxTotal = maxBody, maxTotal
	if err := bodies.setDir(dir); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = bodies.setDir("")
		bodies.maxBody, bodies.maxTotal = oldBody, oldTotal
	})
	captures.clear()
	return dir
}

// roundTrip runs one request through the proxy handler over a real connection.
func roundTrip(t *testing.T, upstream http.HandlerFunc, body []byte) ([]byte, error, Capture, string) {
	t.Helper()
	up := httptest.NewServer(upstream)
	defer up.Close()
	p := &proxy{client: &http.Client{Transport: &http.Transport{}}}
	front := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.URL.Scheme = "http"
		r.Host = strings.TrimPrefix(up.URL, "http://")
		p.serveHTTP(w, r)
	}))
	defer front.Close()
	resp, err := http.Post(front.URL+"/x?q=1", "application/octet-stream", bytes.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	got, readErr := io.ReadAll(resp.Body)
	// The capture is recorded just after the last byte reaches the client.
	for i := 0; i < 200 && len(captures.snapshot()) == 0; i++ {
		time.Sleep(10 * time.Millisecond)
	}
	all := captures.snapshot()
	if len(all) != 1 {
		t.Fatalf("expected 1 capture, got %d", len(all))
	}
	return got, readErr, all[0], up.URL
}

func echo(w http.ResponseWriter, r *http.Request) {
	b, _ := io.ReadAll(r.Body)
	_, _ = w.Write(b)
}

func readStored(t *testing.T, dir, name string) []byte {
	t.Helper()
	if name == "" {
		t.Fatal("body was not stored")
	}
	b, err := os.ReadFile(filepath.Join(dir, name))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestStoresCompleteBodiesAndURLWithPort(t *testing.T) {
	dir := useBodyDir(t, 25<<20, 500<<20)
	payload := bytes.Repeat([]byte("0123456789"), 200_000) // over the 1 MiB request buffer
	got, err, c, upURL := roundTrip(t, echo, payload)
	if err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("traffic altered: %v, %d bytes", err, len(got))
	}
	if !bytes.Equal(readStored(t, dir, c.ReqBodyFile), payload) || !bytes.Equal(readStored(t, dir, c.RespBodyFile), payload) {
		t.Fatal("stored body differs")
	}
	if c.ReqBodyTruncated || c.RespBodyTruncated {
		t.Fatal("complete body marked truncated")
	}
	if c.URL != upURL+"/x?q=1" {
		t.Fatalf("URL = %q", c.URL)
	}
}

func TestBodyLimitMarksTruncated(t *testing.T) {
	dir := useBodyDir(t, 1000, 500<<20)
	payload := bytes.Repeat([]byte("a"), 5000)
	got, _, c, _ := roundTrip(t, echo, payload)
	if len(got) != 5000 {
		t.Fatalf("client got %d bytes", len(got))
	}
	if n := len(readStored(t, dir, c.RespBodyFile)); n != 1000 || !c.RespBodyTruncated || !c.ReqBodyTruncated {
		t.Fatalf("stored %d, truncated %v/%v", n, c.ReqBodyTruncated, c.RespBodyTruncated)
	}
}

func TestBodyExactlyAtLimitIsComplete(t *testing.T) {
	useBodyDir(t, 1000, 500<<20)
	_, _, c, _ := roundTrip(t, echo, bytes.Repeat([]byte("a"), 1000))
	if c.RespBodyTruncated || c.ReqBodyTruncated {
		t.Fatal("body at the limit marked truncated")
	}
}

func TestStorageFailureDoesNotAffectTraffic(t *testing.T) {
	dir := useBodyDir(t, 25<<20, 500<<20)
	if err := os.RemoveAll(dir); err != nil {
		t.Fatal(err)
	}
	got, err, c, _ := roundTrip(t, echo, []byte("hello"))
	if err != nil || string(got) != "hello" {
		t.Fatalf("traffic affected: %v %q", err, got)
	}
	if c.RespBodyFile != "" || c.RespPreview != "hello" {
		t.Fatalf("unexpected capture: file=%q preview=%q", c.RespBodyFile, c.RespPreview)
	}
}

func TestInterruptedResponseMarkedTruncated(t *testing.T) {
	useBodyDir(t, 25<<20, 500<<20)
	_, readErr, c, _ := roundTrip(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		w.Header().Set("Content-Length", "100")
		_, _ = w.Write([]byte("partial"))
	}, []byte("x"))
	if readErr == nil {
		t.Fatal("expected the client to see an interrupted body")
	}
	if !c.RespBodyTruncated || c.RespBodyFile == "" || c.Error == "" {
		t.Fatalf("capture = %+v", c)
	}
}

func TestEvictsOldestAndCleansPartials(t *testing.T) {
	dir := useBodyDir(t, 1000, 1000)
	base := time.Now().Add(-time.Hour)
	for i, name := range []string{"old", "mid", "new"} {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, make([]byte, 400), 0o600); err != nil {
			t.Fatal(err)
		}
		ts := base.Add(time.Duration(i) * time.Minute)
		_ = os.Chtimes(path, ts, ts)
	}
	_ = os.WriteFile(filepath.Join(dir, "dead"+partialSuffix), []byte("x"), 0o600)
	if err := bodies.setDir(dir); err != nil {
		t.Fatal(err)
	}
	entries, _ := os.ReadDir(dir)
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	if strings.Join(names, ",") != "mid,new" {
		t.Fatalf("left %v", names)
	}
	w := bodies.newWriter("resp")
	_, _ = w.Write(make([]byte, 400))
	name, _ := w.finish()
	if _, err := os.Stat(filepath.Join(dir, name)); err != nil {
		t.Fatal("newest body was evicted")
	}
	if _, err := os.Stat(filepath.Join(dir, "mid")); !os.IsNotExist(err) {
		t.Fatal("oldest body was kept")
	}
}

func TestCaptureURLDropsOnlyDefaultPort(t *testing.T) {
	for in, want := range map[string]string{
		"https://a.com:443/x?y=:443": "https://a.com/x?y=:443",
		"http://a.com:80/":           "http://a.com/",
		"https://a.com:8443/":        "https://a.com:8443/",
		"https://a.com:80/":          "https://a.com:80/",
		"https://[::1]:443/":         "https://[::1]/",
	} {
		u, err := url.Parse(in)
		if err != nil {
			t.Fatal(err)
		}
		if got := captureURL(*u); got != want {
			t.Errorf("%s: got %s, want %s", in, got, want)
		}
	}
}
