// Extract one container's embedded command for offline execution tests.
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"

	"k8s.io/apimachinery/pkg/util/yaml"
)

func main() {
	if len(os.Args) != 4 {
		fmt.Fprintln(os.Stderr, "usage: demo-command-export manifest deployment container")
		os.Exit(2)
	}
	f, err := os.Open(os.Args[1])
	if err != nil {
		panic(err)
	}
	defer f.Close()
	decoder := yaml.NewYAMLOrJSONDecoder(f, 4096)
	for {
		var doc struct {
			Kind     string `json:"kind"`
			Metadata struct {
				Name string `json:"name"`
			} `json:"metadata"`
			Spec struct {
				Template struct {
					Spec struct {
						Containers []struct {
							Name string   `json:"name"`
							Args []string `json:"args"`
						} `json:"containers"`
					} `json:"spec"`
				} `json:"template"`
			} `json:"spec"`
		}
		if err := decoder.Decode(&doc); err == io.EOF {
			break
		} else if err != nil {
			panic(err)
		}
		if doc.Kind != "Deployment" || doc.Metadata.Name != os.Args[2] {
			continue
		}
		for _, container := range doc.Spec.Template.Spec.Containers {
			if container.Name == os.Args[3] {
				if err := json.NewEncoder(os.Stdout).Encode(container.Args); err != nil {
					panic(err)
				}
				return
			}
		}
	}
	fmt.Fprintln(os.Stderr, "container command not found")
	os.Exit(1)
}
