package main

import (
	"reflect"
	"testing"
)

func TestSplitCSVNormalizesOrigins(t *testing.T) {
	got := splitCSV(" https://ui.example/ , http://localhost:5173 ,, * ")
	want := []string{"https://ui.example", "http://localhost:5173", "*"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("splitCSV() = %#v, want %#v", got, want)
	}
}
