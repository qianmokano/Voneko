package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"strings"
	"time"

	"vocat/internal/config"
	"vocat/internal/developer"
	"vocat/internal/store"
)

// developerEnabledSettingKey is the app_settings key that gates the entire
// plugin/extension system. When absent the developer mode defaults to off, so
// a fresh install exposes no plugin surface until an operator explicitly turns
// it on with `voneko develop on` and restarts the service.
const developerEnabledSettingKey = developer.EnabledSettingKey

// runDevelop handles the hidden `voneko develop on|off` subcommand. It is
// intentionally excluded from printUsage and the interactive menu: the plugin
// system is an opt-in developer surface, and the toggle must be typed in full
// to activate it. The flag is persisted to app_settings and takes effect on
// the next server start (run() reads it before creating the plugin manager).
func runDevelop(args []string, logger *slog.Logger) error {
	if len(args) == 0 {
		return errors.New(`usage: voneko develop <on|off>`)
	}
	enabled, ok := parseDevelopArg(args[0])
	if !ok {
		return fmt.Errorf(`voneko develop: invalid argument %q (expected "on" or "off")`, args[0])
	}

	// config.Load() resolves the same per-user database the LaunchAgent daemon
	// opens (~/Library/Application Support/Voneko/voneko.db).
	cfg, err := config.Load()
	if err != nil {
		return fmt.Errorf("load configuration: %w", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	// Opening the new database first would stop the daemon from adopting the
	// data from before the rename.
	if _, statErr := os.Stat(cfg.DatabasePath); errors.Is(statErr, os.ErrNotExist) {
		if legacyDir := legacyDataDir(cfg); legacyDir != "" {
			legacyLock, err := adoptLegacyData(ctx, legacyDir, cfg.DatabasePath, logger)
			if err != nil {
				return err
			}
			defer legacyLock.Close()
		}
	}

	database, err := store.Open(ctx, cfg.DatabasePath)
	if err != nil {
		return fmt.Errorf("open database: %w", err)
	}
	defer database.Close()

	payload, err := json.Marshal(map[string]bool{"enabled": enabled})
	if err != nil {
		return fmt.Errorf("encode developer flag: %w", err)
	}
	if err := database.UpsertAppSetting(ctx, store.AppSetting{
		Key:   developerEnabledSettingKey,
		Value: payload,
	}); err != nil {
		return fmt.Errorf("persist developer flag: %w", err)
	}
	if !enabled {
		if err := developer.ResetExperimental(ctx, database); err != nil {
			return fmt.Errorf("reset developer settings: %w", err)
		}
	}

	if enabled {
		fmt.Printf("开发者模式已开启。重启 voneko 服务后插件功能生效。\n数据库：%s\n", cfg.DatabasePath)
		fmt.Printf("Developer mode enabled. Restart the voneko service for plugins to take effect.\nDatabase: %s\n", cfg.DatabasePath)
	} else {
		fmt.Printf("开发者模式已关闭。重启 voneko 服务后插件功能将停用。\n数据库：%s\n", cfg.DatabasePath)
		fmt.Printf("Developer mode disabled. Restart the voneko service to deactivate plugins.\nDatabase: %s\n", cfg.DatabasePath)
	}
	return nil
}

func parseDevelopArg(arg string) (bool, bool) {
	switch strings.ToLower(strings.TrimSpace(arg)) {
	case "on", "1", "true", "yes":
		return true, true
	case "off", "0", "false", "no":
		return false, true
	default:
		return false, false
	}
}

// isDeveloperEnabled reads the persisted developer-mode flag. A missing record
// or an unparseable value resolves to false — the system defaults closed, so
// any read failure keeps plugins off rather than exposing them by accident.
func isDeveloperEnabled(ctx context.Context, database *store.Store) bool {
	return developer.Enabled(ctx, database)
}
