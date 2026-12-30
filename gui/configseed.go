package main

import (
	"os"
	"path/filepath"
	"regexp"
)

// Match common.sh. Never use a shared backup when profile ownership is unclear.
func ensureConfigFile(root string) {
	if root == "" {
		return
	}
	cfg := filepath.Join(root, "config.env")
	stuff := filepath.Join(root, "stuff")
	profiles := filepath.Join(stuff, "profiles")
	backup := filepath.Join(stuff, "backups", "config.env")
	var snapshot string
	marker, err := os.ReadFile(filepath.Join(profiles, "active"))
	if err == nil {
		if !regexp.MustCompile(`^p[0-9]{1,6}\n$`).Match(marker) {
			return
		}
		dir := filepath.Join(profiles, string(marker[:len(marker)-1]))
		if info, err := os.Stat(dir); err != nil || !info.IsDir() {
			return
		}
		backup = filepath.Join(dir, "backups", "config.env")
		snapshot = filepath.Join(dir, "config.env")
	} else {
		entries, readErr := os.ReadDir(profiles)
		if !os.IsNotExist(err) || (readErr != nil && !os.IsNotExist(readErr)) {
			return
		}
		for _, entry := range entries {
			if match, _ := filepath.Match("p[0-9]*", entry.Name()); match {
				return
			}
		}
	}
	if _, err := os.Stat(cfg); os.IsNotExist(err) {
		for _, src := range []string{backup, snapshot, filepath.Join(stuff, "templates", "recoveries", "config.env")} {
			if src == "" {
				continue
			}
			raw, err := os.ReadFile(src)
			if os.IsNotExist(err) {
				continue
			}
			if err != nil || os.WriteFile(cfg, raw, 0o644) != nil {
				return
			}
			break
		}
	}
	raw, err := os.ReadFile(cfg)
	if err != nil {
		return
	}
	if old, err := os.ReadFile(backup); err == nil && string(old) == string(raw) {
		return
	}
	if os.MkdirAll(filepath.Dir(backup), 0o755) == nil {
		_ = os.WriteFile(backup, raw, 0o644)
	}
}
