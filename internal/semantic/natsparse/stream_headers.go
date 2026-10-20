package natsparse

// headerScanner validates a bounded header section without buffering any field
// values or status descriptions. Only a three-digit status survives a line.
type headerScanner struct {
	remaining uint64
	first     bool
	cr        bool
	done      bool
	position  int
	colon     bool
	statusKey bool
	digits    int
	code      int32
	tail      bool
	status    int32
	hasStatus bool
}

func (h *headerScanner) feed(data []byte) (int, bool) {
	for i, b := range data {
		if h.remaining == 0 {
			return i, h.done
		}
		h.remaining--
		if h.cr {
			if b != '\n' || !h.endLine() {
				return i + 1, false
			}
			h.cr = false
		} else if b == '\r' {
			h.cr = true
		} else {
			if b == '\n' || !h.byte(b) {
				return i + 1, false
			}
			h.position++
		}
		if h.done && h.remaining != 0 || h.remaining == 0 && !h.done {
			return i + 1, false
		}
	}
	return len(data), true
}

func (h *headerScanner) byte(b byte) bool {
	if h.first {
		const version = "NATS/1.0"
		if h.position < len(version) {
			return b == version[h.position]
		}
		if h.position == len(version) && b != ' ' && b != '\t' {
			return false
		}
		return h.statusByte(b, true)
	}
	if !h.colon {
		if b == ':' {
			h.colon = true
			h.statusKey = h.statusKey && h.position == len("Status")
			return h.position != 0
		}
		if b < 33 || b > 126 {
			return false
		}
		h.statusKey = h.statusKey && h.position < len("Status") && b == "Status"[h.position]
		return true
	}
	if h.statusKey {
		return h.statusByte(b, false)
	}
	return true
}

func (h *headerScanner) statusByte(b byte, description bool) bool {
	if h.tail {
		return description || b == ' ' || b == '\t'
	}
	if h.digits == 0 && (b == ' ' || b == '\t') {
		return true
	}
	if h.digits == 3 {
		h.tail = b == ' ' || b == '\t'
		return h.tail
	}
	if b < '0' || b > '9' {
		return false
	}
	h.code = h.code*10 + int32(b-'0')
	h.digits++
	return true
}

func (h *headerScanner) endLine() bool {
	if h.first && h.position < len("NATS/1.0") {
		return false
	}
	if h.first && h.position > len("NATS/1.0") && h.digits == 0 {
		return false
	}
	if !h.first && h.position == 0 {
		h.done = true
		return true
	}
	if !h.first && !h.colon {
		return false
	}
	if h.first || h.statusKey {
		if h.digits != 0 && h.digits != 3 || !h.first && h.digits == 0 {
			return false
		}
		if h.digits != 0 {
			if h.hasStatus || h.code < 100 {
				return false
			}
			h.status, h.hasStatus = h.code, true
		}
	}
	h.first, h.position, h.colon, h.statusKey = false, 0, false, true
	h.code, h.digits, h.tail = 0, 0, false
	return true
}
