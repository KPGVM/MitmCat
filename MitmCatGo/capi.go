package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"runtime/debug"
	"sync"
	"unsafe"
)

var (
	cAPIMu    sync.Mutex
	memOnce   sync.Once
)

func configureExtensionMemory() {
	memOnce.Do(func() {
		// iOS Network Extensions have a strict ~50 MiB Jetsam limit.
		debug.SetGCPercent(25)
		debug.SetMemoryLimit(24 << 20)
	})
}

//export mitmcat_start
func mitmcat_start(port C.int, logPath *C.char) C.int {
	cAPIMu.Lock()
	defer cAPIMu.Unlock()
	configureExtensionMemory()
	if logPath != nil && *logPath != 0 {
		setLogPath(C.GoString(logPath))
	}
	if port <= 0 || port > 65535 {
		return -1
	}
	if err := startMitm(int(port)); err != nil {
		logf("start failed: %v", err)
		return -1
	}
	logf("proxy started on 127.0.0.1:%d", int(port))
	return 0
}

//export mitmcat_set_body_dir
func mitmcat_set_body_dir(path *C.char) C.int {
	dir := ""
	if path != nil {
		dir = C.GoString(path)
	}
	if err := bodies.setDir(dir); err != nil {
		logf("body storage unavailable: %v", err)
		return -1
	}
	return 0
}

//export mitmcat_stop
func mitmcat_stop() {
	cAPIMu.Lock()
	defer cAPIMu.Unlock()
	stopMitm()
	logf("proxy stopped")
}

//export mitmcat_captures_json
func mitmcat_captures_json() *C.char {
	return C.CString(capturesJSON())
}

//export mitmcat_captures_since_json
func mitmcat_captures_since_json(afterID C.longlong) *C.char {
	return C.CString(capturesSinceJSON(int64(afterID)))
}

//export mitmcat_clear_captures
func mitmcat_clear_captures() {
	captures.clear()
}

//export mitmcat_log_tail
func mitmcat_log_tail() *C.char {
	return C.CString(readLogTail(64 * 1024))
}

//export mitmcat_clear_log
func mitmcat_clear_log() {
	clearLog()
}

//export mitmcat_free_string
func mitmcat_free_string(p *C.char) {
	C.free(unsafe.Pointer(p))
}

func main() {}
