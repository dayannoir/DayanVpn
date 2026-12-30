//go:build windows

package main

import (
	"errors"
	"time"

	"golang.org/x/sys/windows"
)

// readBenchmarkProcessTimes reads kernel+user CPU time without adding a
// monitoring dependency. The handle is closed before returning; if a process
// has already exited and the handle can no longer be queried, the caller uses
// its last periodic sample and records the error.
func readBenchmarkProcessTimes(pid int) (benchmarkProcessTimes, error) {
	if pid <= 0 {
		return benchmarkProcessTimes{}, errors.New("invalid process ID")
	}
	handle, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, uint32(pid))
	if err != nil {
		return benchmarkProcessTimes{}, err
	}
	defer windows.CloseHandle(handle)
	var creation, exit, kernel, user windows.Filetime
	if err := windows.GetProcessTimes(handle, &creation, &exit, &kernel, &user); err != nil {
		return benchmarkProcessTimes{}, err
	}
	return benchmarkProcessTimes{
		kernel: benchmarkFiletimeDuration(kernel),
		user:   benchmarkFiletimeDuration(user),
	}, nil
}

func benchmarkFiletimeDuration(value windows.Filetime) time.Duration {
	// FILETIME is expressed in 100-nanosecond ticks.
	ticks := uint64(value.HighDateTime)<<32 | uint64(value.LowDateTime)
	return time.Duration(ticks) * 100
}
