package service

import (
	"context"
	"errors"
	"path/filepath"
	"strings"
	"time"
)

const maxRecentFailures = 50

func diagnosticMediaType(resources []Resource) string {
	if len(resources) == 2 && rawJPEGPair([]string{resources[0].Name, resources[1].Name}) {
		return "raw_jpeg"
	}
	heic := false
	for _, resource := range resources {
		ext := strings.ToLower(filepath.Ext(resource.Name))
		heic = heic || ext == ".heic" || ext == ".heif"
	}
	if len(resources) == 2 {
		if heic {
			return "heic_live_photo"
		}
		return "live_photo"
	}
	if heic {
		return "heic"
	}
	if len(resources) == 1 {
		switch strings.ToLower(filepath.Ext(resources[0].Name)) {
		case ".jpg", ".jpeg":
			return "jpeg"
		case ".png":
			return "png"
		case ".mov", ".mp4", ".m4v":
			return "video"
		}
	}
	return "other"
}

// State files may come from older versions. Never copy arbitrary error strings
// or extensions into diagnostic output, even when a job has failed.
func diagnosticFailure(code string) string {
	switch code {
	case "remote_live_photo_component_exists", "commit_outcome_unknown",
		"upload_failed_retrying", "upload_failed_check_account_and_network",
		"waiting_for_native_auth", "paused", "import_interrupted":
		return code
	case "":
		return "unspecified"
	default:
		return "other"
	}
}

// Strict fixed-enum classifier: never echoes raw error text, tokens, names or URLs.
func classifyErrorDetail(err error) string {
	if err == nil {
		return "none"
	}
	if errors.Is(err, errRemoteComponentExists) {
		return "remote_component_exists"
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "timeout"
	}
	if errors.Is(err, context.Canceled) {
		return "canceled"
	}
	msg := strings.ToLower(err.Error())
	switch {
	case strings.Contains(msg, "429") || strings.Contains(msg, "too many requests") || strings.Contains(msg, "rate limit"):
		return "http_429_rate_limit"
	case strings.Contains(msg, "401") || strings.Contains(msg, "unauthenticated") || strings.Contains(msg, "unauthorized"):
		return "http_401_unauthorized"
	case strings.Contains(msg, "403") || strings.Contains(msg, "forbidden"):
		return "http_403_forbidden"
	case strings.Contains(msg, "500") || strings.Contains(msg, "502") || strings.Contains(msg, "503") || strings.Contains(msg, "504"):
		return "http_5xx_server"
	case strings.Contains(msg, "400") || strings.Contains(msg, "404") || strings.Contains(msg, "409") || strings.Contains(msg, "413"):
		return "http_4xx_client"
	case strings.Contains(msg, "authorization unavailable") || strings.Contains(msg, "authorize this"):
		return "native_auth_missing"
	case strings.Contains(msg, "media pairing failed"):
		return "pairing_failed"
	case strings.Contains(msg, "not a live photo pair"):
		return "not_live_photo_pair"
	case strings.Contains(msg, "remote duplicate check failed"):
		return "remote_dup_check_failed"
	case strings.Contains(msg, "timeout") || strings.Contains(msg, "timed out") || strings.Contains(msg, "deadline exceeded"):
		return "timeout"
	case strings.Contains(msg, "eof") || strings.Contains(msg, "connection reset") || strings.Contains(msg, "broken pipe") || strings.Contains(msg, "forcibly closed"):
		return "eof_or_reset"
	case strings.Contains(msg, "tls") || strings.Contains(msg, "certificate") || strings.Contains(msg, "handshake"):
		return "tls_error"
	case strings.Contains(msg, "no such host") || strings.Contains(msg, "lookup"):
		return "dns_error"
	default:
		return "unclassified"
	}
}

func (e *Engine) appendFailureRecord(j *Job, phase string, err error) {
	if j == nil {
		return
	}
	rec := FailureRecord{
		Timestamp: time.Now().Unix(),
		MediaType: diagnosticMediaType(j.Resources),
		Quality:   j.Quality,
		Phase:     phase,
		Code:      diagnosticFailure(j.Error),
		Detail:    classifyErrorDetail(err),
		Attempts:  j.Attempts,
	}
	e.state.RecentFailures = append(e.state.RecentFailures, rec)
	if len(e.state.RecentFailures) > maxRecentFailures {
		trimmed := make([]FailureRecord, maxRecentFailures)
		copy(trimmed, e.state.RecentFailures[len(e.state.RecentFailures)-maxRecentFailures:])
		e.state.RecentFailures = trimmed
	}
}

type mediaSummary struct {
	States       map[string]int `json:"states"`
	FailureCodes map[string]int `json:"failureCodes"`
}

// Caller holds e.mu. No account, asset, filename, hash, token or media key is
// exported. Profiles describe the immutable job policy, not verified cloud data.
func (e *Engine) uploadSummary() map[string]any {
	modes := map[string]any{}
	counts := map[string]map[string]int{}
	for _, mode := range []struct {
		name, model string
		policy      int
	}{{"original", "Pixel XL", 3}, {"saver", "Pixel 2", 1}, {"quota", "Pixel 8", 3}} {
		states := map[string]int{}
		counts[mode.name] = states
		modes[mode.name] = map[string]any{"model": mode.model, "storagePolicy": mode.policy, "uploadQuality": 1, "states": states}
	}
	media := map[string]*mediaSummary{}
	for _, job := range e.state.Jobs {
		if states := counts[job.Quality]; states != nil {
			states[job.State]++
		}
		kind := diagnosticMediaType(job.Resources)
		entry := media[kind]
		if entry == nil {
			entry = &mediaSummary{States: map[string]int{}, FailureCodes: map[string]int{}}
			media[kind] = entry
		}
		entry.States[job.State]++
		if job.Error != "" || job.State == "failed" {
			entry.FailureCodes[diagnosticFailure(job.Error)]++
		}
	}
	failures := e.state.RecentFailures
	if failures == nil {
		failures = []FailureRecord{}
	}
	conditions := map[string]bool{"online": e.online, "wifi": e.wifi, "charging": e.charging, "paused": e.state.Options.Paused}
	return map[string]any{"completionRevision": e.state.CompletionRevision, "defaultQuality": e.state.Options.Quality, "profiles": modes, "mediaTypes": media, "recentFailures": failures, "conditions": conditions, "serverQualityVerified": false}
}
