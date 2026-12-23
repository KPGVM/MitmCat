package main

import (
	"crypto/rand"
	"encoding/hex"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
)

const (
	defaultMaxBodyBytes  = 25 << 20
	defaultMaxTotalBytes = 500 << 20
	partialSuffix        = ".part"
)

// bodyStore keeps complete message bodies on disk so they never occupy the
// extension's small memory budget. Failures only lose the stored copy.
type bodyStore struct {
	mu       sync.Mutex
	dir      string
	maxBody  int64
	maxTotal int64
	total    int64
}

var bodies = &bodyStore{maxBody: defaultMaxBodyBytes, maxTotal: defaultMaxTotalBytes}

// setDir enables storage in dir; an empty dir disables it.
func (s *bodyStore) setDir(dir string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.dir = ""
	s.total = 0
	if dir == "" {
		return nil
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	// Partial files left behind by a killed extension belong to no capture.
	leftovers, _ := filepath.Glob(filepath.Join(dir, "*"+partialSuffix))
	for _, path := range leftovers {
		_ = os.Remove(path)
	}
	s.dir = dir
	s.evictLocked()
	return nil
}

func (s *bodyStore) newWriter(kind string) *bodyWriter {
	s.mu.Lock()
	defer s.mu.Unlock()
	return &bodyWriter{store: s, dir: s.dir, kind: kind, limit: s.maxBody}
}

func (s *bodyStore) added(size int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.total += size
	if s.total > s.maxTotal {
		s.evictLocked()
	}
}

// evictLocked rescans the folder, since the app deletes files too, and removes
// the oldest finished bodies until the total fits.
func (s *bodyStore) evictLocked() {
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		logf("body storage scan: %v", err)
		return
	}
	files := make([]os.FileInfo, 0, len(entries))
	s.total = 0
	for _, e := range entries {
		if e.IsDir() || strings.HasSuffix(e.Name(), partialSuffix) {
			continue
		}
		if info, err := e.Info(); err == nil {
			files = append(files, info)
			s.total += info.Size()
		}
	}
	if s.total <= s.maxTotal {
		return
	}
	sort.Slice(files, func(i, j int) bool { return files[i].ModTime().Before(files[j].ModTime()) })
	// Free some headroom so a full folder is not rescanned for every body.
	target := s.maxTotal - s.maxTotal/10
	for _, info := range files {
		if s.total <= target {
			break
		}
		if err := os.Remove(filepath.Join(s.dir, info.Name())); err == nil || os.IsNotExist(err) {
			s.total -= info.Size()
		}
	}
}

// bodyWriter tees one body to disk. Write always reports success so that a
// storage problem cannot interrupt proxied traffic.
type bodyWriter struct {
	mu        sync.Mutex
	store     *bodyStore
	dir       string
	kind      string
	limit     int64
	file      *os.File
	name      string
	written   int64
	truncated bool
	closed    bool
}

func (b *bodyWriter) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.closed || b.dir == "" || len(p) == 0 {
		return len(p), nil
	}
	chunk := p
	if remain := b.limit - b.written; int64(len(chunk)) > remain {
		chunk = chunk[:remain]
		b.truncated = true
	}
	if len(chunk) == 0 {
		return len(p), nil
	}
	if b.file == nil {
		var id [16]byte
		_, err := rand.Read(id[:])
		if err == nil {
			b.name = hex.EncodeToString(id[:]) + "-" + b.kind
			b.file, err = os.OpenFile(b.partialPath(), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
		}
		if err != nil {
			b.file = nil
			b.closed = true
			logf("body storage create: %v", err)
			return len(p), nil
		}
	}
	if _, err := b.file.Write(chunk); err != nil {
		logf("body storage write: %v", err)
		b.discardLocked()
		return len(p), nil
	}
	b.written += int64(len(chunk))
	return len(p), nil
}

// finish publishes the file and returns its name, or "" if nothing was stored.
func (b *bodyWriter) finish() (name string, truncated bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.closed || b.file == nil {
		b.closed = true
		return "", false
	}
	b.closed = true
	err := b.file.Close()
	if err == nil {
		err = os.Rename(b.partialPath(), filepath.Join(b.dir, b.name))
	}
	if err != nil {
		logf("body storage finish: %v", err)
		_ = os.Remove(b.partialPath())
		return "", false
	}
	b.store.added(b.written)
	return b.name, b.truncated
}

// discard drops an unfinished body; it does nothing after finish.
func (b *bodyWriter) discard() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.discardLocked()
}

func (b *bodyWriter) discardLocked() {
	if b.closed {
		return
	}
	b.closed = true
	if b.file != nil {
		_ = b.file.Close()
		_ = os.Remove(b.partialPath())
	}
}

func (b *bodyWriter) partialPath() string {
	return filepath.Join(b.dir, b.name+partialSuffix)
}
