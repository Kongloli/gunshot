package backend

import (
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

var (
	ErrGunshotRemoteComponentExists = errors.New("remote Live Photo component already exists")
	ErrGunshotMediaPairingFailed    = errors.New("media pairing failed")
	ErrGunshotNotLivePhotoPair      = errors.New("not a Live Photo pair")
)

type contextTransport struct {
	ctx  context.Context
	base http.RoundTripper
}

func (t contextTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	if err := t.ctx.Err(); err != nil {
		if r.Body != nil {
			_ = r.Body.Close()
		}
		return nil, err
	}
	// Keep the request/client deadline as well as the upload's cancellation.
	ctx, cancel := context.WithCancel(r.Context())
	stop := context.AfterFunc(t.ctx, cancel)
	done := func() { stop(); cancel() }
	response, err := t.base.RoundTrip(r.Clone(ctx))
	if err != nil || response == nil || response.Body == nil {
		done()
	} else {
		// RoundTrip ends at headers, not when the response body has been consumed.
		response.Body = &gunshotContextBody{ReadCloser: response.Body, done: done}
	}
	return response, err
}

type gunshotContextBody struct {
	io.ReadCloser
	done func()
}

func (b *gunshotContextBody) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	if err != nil {
		b.done()
	}
	return n, err
}
func (b *gunshotContextBody) Close() error { b.done(); return b.ReadCloser.Close() }

// GunshotResolveUploadWork tries upstream Apple MakerNote pairing first, and
// for 2-file jobs exported from one iOS PHAsset (such as iPhone 16/17
// FullSizeRender.heic + FullSizeRender.mov where ImageIO rewrites MakerNote
// offsets or QuickTime timing tracks) trusts the PhotoKit still+video pair.
func GunshotResolveUploadWork(ctx context.Context, paths []string) (UploadWorkItem, error) {
	if err := ctx.Err(); err != nil {
		return UploadWorkItem{}, err
	}
	items, warnings := ClassifyUploadWork(paths, LivePhotoClassificationOptions{
		Enabled:        len(paths) == 2,
		SkipIncomplete: true,
		Cancelled:      func() bool { return ctx.Err() != nil },
	}, nil)
	if err := ctx.Err(); err != nil {
		return UploadWorkItem{}, err
	}
	if len(warnings) == 0 && len(items) == 1 {
		if len(paths) != 2 || items[0].Kind == UploadWorkLivePhoto {
			return items[0], nil
		}
		if pair, ok := gunshotPhotoKitLivePhotoPair(paths); ok {
			return UploadWorkItem{Kind: UploadWorkLivePhoto, LivePhoto: &pair}, nil
		}
		return UploadWorkItem{}, ErrGunshotNotLivePhotoPair
	}
	if len(paths) == 2 {
		if pair, ok := gunshotPhotoKitLivePhotoPair(paths); ok {
			return UploadWorkItem{Kind: UploadWorkLivePhoto, LivePhoto: &pair}, nil
		}
	}
	return UploadWorkItem{}, ErrGunshotMediaPairingFailed
}

func gunshotPhotoKitLivePhotoPair(paths []string) (LivePhotoPair, bool) {
	if len(paths) != 2 {
		return LivePhotoPair{}, false
	}
	var photoPath, videoPath string
	for _, p := range paths {
		info, err := os.Stat(p)
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 {
			return LivePhotoPair{}, false
		}
		switch strings.ToLower(filepath.Ext(p)) {
		case ".heic", ".heif", ".jpg", ".jpeg", ".png", ".tif", ".tiff", ".avif":
			photoPath = p
		case ".mov", ".mp4", ".m4v":
			videoPath = p
		}
	}
	if photoPath == "" || videoPath == "" {
		return LivePhotoPair{}, false
	}
	return LivePhotoPair{PhotoPath: photoPath, VideoPath: videoPath}, true
}

// GunshotUpload keeps upstream's ordinary and paired upload paths intact.
func GunshotUpload(ctx context.Context, paths []string, opts UploadOptions, reporter UploadReporter) (string, error) {
	item, err := GunshotResolveUploadWork(ctx, paths)
	if err != nil {
		return "", err
	}
	api, err := NewApi(opts.Api)
	if err != nil {
		return "", err
	}
	api.client.Transport = contextTransport{ctx, api.client.Transport}
	return gunshotUploadWorkItem(ctx, api, item, opts, reporter)
}

func gunshotUploadWorkItem(ctx context.Context, api *Api, item UploadWorkItem, opts UploadOptions, reporter UploadReporter) (string, error) {
	// A hash match proves that a component exists, not that the Live Photo is
	// complete. Let upstream attach the MOV and require its commit result.
	opts.UpdateExistingPhotosToLive = true
	key, skipped, err := uploadWorkItem(ctx, api, item, opts, 0, reporter)
	if skipped && err == nil && item.Kind == UploadWorkLivePhoto {
		// With updates enabled, pinned upstream skips only a remote MOV without
		// its still. Create the still first, then use the verified still-first
		// reconciliation path; do not guess the private VideoOriginal request.
		stillOpts := opts
		stillOpts.ForceUpload = false
		stillOpts.DeleteFromHost = false // Both files are needed until linked.
		if _, err := uploadSingleFile(ctx, api, item.LivePhoto.PhotoPath, stillOpts, 0, reporter); err != nil {
			return "", err
		}
		key, skipped, err = uploadWorkItem(ctx, api, item, opts, 0, reporter)
	}
	if skipped && err == nil {
		return "", ErrGunshotRemoteComponentExists
	}
	return key, err
}
