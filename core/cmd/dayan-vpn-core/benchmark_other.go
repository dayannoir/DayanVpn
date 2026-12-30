//go:build !windows

package main

import "errors"

func readBenchmarkProcessTimes(int) (benchmarkProcessTimes, error) {
	return benchmarkProcessTimes{}, errors.New("process CPU times are only available on Windows")
}
