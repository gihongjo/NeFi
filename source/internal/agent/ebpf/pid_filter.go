package ebpf

// PIDFilter decides whether proc-scanned instrumentation may inspect and
// attach to a process. A denied PID must not proceed to ELF symbol lookup.
type PIDFilter func(pid uint32, exePath, comm string) bool
