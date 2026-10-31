//go:build linux

package main

import (
	"fmt"
	"log"
	"runtime"
	"runtime/debug"
	"strconv"
	"strings"
	"time"
)

const runtimeMemoryLogInterval = 5 * time.Minute

func configureGoMemoryLimit(containerLimitRaw string, percent int) (int64, error) {
	if percent == 0 {
		log.Printf("[memory] Go runtime soft limit disabled")
		return 0, nil
	}

	containerLimitRaw = strings.TrimSpace(containerLimitRaw)
	if containerLimitRaw == "" {
		log.Printf("[memory] %s is empty; Go runtime soft limit not configured", containerMemoryLimitEnv)
		return 0, nil
	}
	containerLimit, err := strconv.ParseInt(containerLimitRaw, 10, 64)
	if err != nil || containerLimit <= 0 {
		return 0, fmt.Errorf("%s must be a positive byte count, got %q", containerMemoryLimitEnv, containerLimitRaw)
	}

	limit := containerLimit / 100 * int64(percent)
	if limit <= 0 {
		return 0, fmt.Errorf("calculated Go memory limit must be positive")
	}
	debug.SetMemoryLimit(limit)
	log.Printf("[memory] Go runtime soft limit configured: limit_bytes=%d container_limit_bytes=%d percent=%d", limit, containerLimit, percent)
	return limit, nil
}

func runRuntimeMemoryLog(limit int64, interval time.Duration) {
	if interval <= 0 {
		interval = runtimeMemoryLogInterval
	}
	logRuntimeMemory(limit)
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for range ticker.C {
		logRuntimeMemory(limit)
	}
}

func logRuntimeMemory(limit int64) {
	var stats runtime.MemStats
	runtime.ReadMemStats(&stats)
	log.Printf(
		"[memory] heap_alloc_bytes=%d heap_inuse_bytes=%d heap_idle_bytes=%d heap_released_bytes=%d stack_inuse_bytes=%d sys_bytes=%d next_gc_bytes=%d num_gc=%d goroutines=%d go_limit_bytes=%d",
		stats.HeapAlloc,
		stats.HeapInuse,
		stats.HeapIdle,
		stats.HeapReleased,
		stats.StackInuse,
		stats.Sys,
		stats.NextGC,
		stats.NumGC,
		runtime.NumGoroutine(),
		limit,
	)
}
