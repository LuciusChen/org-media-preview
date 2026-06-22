;;; org-media-preview.el --- Temporary Org previews for remote media -*- lexical-binding: t; -*-

;; Author: Lucius Chen
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (org "9.6"))
;; Keywords: multimedia, org, hypermedia
;; URL: https://github.com/LuciusChen/org-media-preview

;;; Commentary:

;; org-media-preview adds temporary previews for remote HTTP(S) media links in
;; Org buffers.  Remote images are displayed from memory.  Remote videos are
;; represented by a thumbnail or a play placeholder; playback is delegated to an
;; external player such as mpv.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'ol)
(require 'org)
(require 'org-element)
(require 'seq)
(require 'subr-x)
(require 'url)

(defgroup org-media-preview nil
  "Temporary previews for remote media links in Org buffers."
  :group 'org
  :prefix "org-media-preview-")

(defcustom org-media-preview-max-width 400
  "Maximum displayed preview width in pixels.
Set this to nil to let Emacs use the image's natural width."
  :type '(choice (const :tag "Natural width" nil)
                 (integer :tag "Pixels"))
  :group 'org-media-preview)

(defcustom org-media-preview-max-height 400
  "Maximum displayed preview height in pixels.
Set this to nil to let Emacs use the image's natural height."
  :type '(choice (const :tag "Natural height" nil)
                 (integer :tag "Pixels"))
  :group 'org-media-preview)

(defcustom org-media-preview-request-timeout 10
  "Timeout in seconds for HTTP requests."
  :type 'number
  :group 'org-media-preview)

(defcustom org-media-preview-process-timeout 20
  "Timeout in seconds for external thumbnail commands."
  :type 'number
  :group 'org-media-preview)

(defcustom org-media-preview-max-concurrent-requests 4
  "Maximum number of concurrent HTTP requests."
  :type 'integer
  :group 'org-media-preview)

(defcustom org-media-preview-max-concurrent-processes 2
  "Maximum number of concurrent external thumbnail processes."
  :type 'integer
  :group 'org-media-preview)

(defcustom org-media-preview-show-progress t
  "When non-nil, show progress messages for batch previews."
  :type 'boolean
  :group 'org-media-preview)

(defcustom org-media-preview-retry-count 1
  "Number of retry attempts for transient preview failures.
This applies to URL request timeouts and external thumbnail command timeouts."
  :type 'integer
  :group 'org-media-preview)

(defcustom org-media-preview-retry-delay 1
  "Delay in seconds before retrying a transient preview failure."
  :type 'number
  :group 'org-media-preview)

(defcustom org-media-preview-user-agent
  "Mozilla/5.0 (compatible; org-media-preview.el)"
  "User-Agent sent by `org-media-preview' HTTP requests.
Set this to nil to use Emacs' default URL user agent."
  :type '(choice (const :tag "Default" nil)
                 string)
  :group 'org-media-preview)

(defcustom org-media-preview-debug nil
  "When non-nil, log preview decisions to `*Messages*'."
  :type 'boolean
  :group 'org-media-preview)

(defcustom org-media-preview-image-extensions
  '("apng" "avif" "gif" "jpeg" "jpg" "png" "svg" "webp")
  "URL extensions treated as image links."
  :type '(repeat string)
  :group 'org-media-preview)

(defcustom org-media-preview-video-extensions
  '("avi" "flv" "m3u8" "m4v" "mkv" "mov" "mp4" "mpeg" "mpg" "ogv" "webm")
  "URL extensions treated as direct video links."
  :type '(repeat string)
  :group 'org-media-preview)

(defcustom org-media-preview-known-video-host-regexp
  (rx (or "youtube.com"
          "youtu.be"
          "twitter.com"
          "x.com"
          "t.co"
          "vimeo.com"
          "bilibili.com"
          "b23.tv"
          "dailymotion.com"
          "nicovideo.jp"
          "twitch.tv"))
  "Regexp matching page URLs that are likely to be playable videos."
  :type 'regexp
  :group 'org-media-preview)

(defcustom org-media-preview-probe-unknown-links nil
  "When non-nil, use HEAD requests to detect media links without extensions.
This affects automatic Org link preview.  `org-media-preview-at-point' probes
the current link regardless of this option."
  :type 'boolean
  :group 'org-media-preview)

(defcustom org-media-preview-enable-video-thumbnails t
  "When non-nil, try to display thumbnails for video links."
  :type 'boolean
  :group 'org-media-preview)

(defcustom org-media-preview-video-thumbnail-play-overlay t
  "When non-nil, draw a centered play mark over video thumbnails.
This uses Emacs' SVG image support.  If SVG is unavailable or the composed
thumbnail cannot be displayed, `org-media-preview' falls back to the original
thumbnail image."
  :type 'boolean
  :group 'org-media-preview)

(defcustom org-media-preview-video-player "mpv"
  "External command used to play video links."
  :type 'string
  :group 'org-media-preview)

(defcustom org-media-preview-video-player-args nil
  "Extra arguments passed to `org-media-preview-video-player'."
  :type '(repeat string)
  :group 'org-media-preview)

(defcustom org-media-preview-ffmpeg-command "ffmpeg"
  "ffmpeg executable used to extract direct-video thumbnails."
  :type 'string
  :group 'org-media-preview)

(defcustom org-media-preview-yt-dlp-command "yt-dlp"
  "yt-dlp executable used to discover thumbnails for video page URLs."
  :type 'string
  :group 'org-media-preview)

(defcustom org-media-preview-video-thumbnail-time 3
  "Timestamp in seconds used when extracting direct-video thumbnails."
  :type 'number
  :group 'org-media-preview)

(defface org-media-preview-placeholder
  '((t :inherit shadow))
  "Face used for loading and unavailable preview placeholders."
  :group 'org-media-preview)

(defface org-media-preview-video
  '((t :inherit link :weight bold))
  "Face used for video play placeholders."
  :group 'org-media-preview)

(defvar org-media-preview--overlays nil
  "Overlays created by `org-media-preview'.")

(defvar org-media-preview--previous-previews nil
  "Previous Org link preview handlers replaced by `org-media-preview-mode'.")

(defvar org-media-preview--generation-counter 0
  "Counter used to identify stale async preview callbacks.")

(defvar org-media-preview--request-queue nil
  "Queued HTTP request work items.")

(defvar org-media-preview--active-requests 0
  "Number of active HTTP request work items.")

(defvar org-media-preview--process-queue nil
  "Queued external process work items.")

(defvar org-media-preview--active-processes 0
  "Number of active external process work items.")

(defvar org-media-preview--image-cache (make-hash-table :test #'equal)
  "Successful image fetch results keyed by URL.")

(defvar org-media-preview--image-inflight (make-hash-table :test #'equal)
  "Image fetch waiter lists keyed by URL.")

(defvar org-media-preview--yt-dlp-cache (make-hash-table :test #'equal)
  "Successful yt-dlp metadata results keyed by URL.")

(defvar org-media-preview--status-cache (make-hash-table :test #'equal)
  "Most recent preview status keyed by URL.")

(defvar org-media-preview--progress nil
  "Current batch preview progress plist, or nil.")

(defconst org-media-preview--url-regexp
  "https?://[^[:space:]<>()\"']+"
  "Regexp matching a plain HTTP(S) URL.")

(defvar org-media-preview-video-map
  (let ((map (make-sparse-keymap)))
    (define-key map [mouse-1] #'org-media-preview-play-at-mouse)
    (define-key map (kbd "RET") #'org-media-preview-play-at-point)
    map)
  "Keymap used on video preview overlays.")

(defun org-media-preview--debug (format-string &rest args)
  "Log FORMAT-STRING with ARGS when `org-media-preview-debug' is non-nil."
  (when org-media-preview-debug
    (apply #'message (concat "org-media-preview: " format-string) args)))

(defun org-media-preview--next-generation ()
  "Return a fresh preview generation token."
  (cl-incf org-media-preview--generation-counter))

(defun org-media-preview--overlay-live-p (ov generation)
  "Return non-nil when OV still belongs to GENERATION."
  (and (overlayp ov)
       (overlay-buffer ov)
       (equal (overlay-get ov 'org-media-preview-generation) generation)))

(defun org-media-preview--record-status (url status message)
  "Record STATUS and MESSAGE for URL."
  (when url
    (puthash url
             (list :status status
                   :message message
                   :time (current-time))
             org-media-preview--status-cache)))

(defun org-media-preview--set-status (ov status message)
  "Set preview OV STATUS and MESSAGE."
  (let ((url (and (overlayp ov)
                  (overlay-get ov 'org-media-preview-url))))
    (when (overlayp ov)
      (overlay-put ov 'org-media-preview-status status)
      (overlay-put ov 'org-media-preview-status-message message))
    (org-media-preview--record-status url status message)
    (org-media-preview--debug "%s: %s" status message)))

(defun org-media-preview--queue-limit (kind)
  "Return the queue limit for KIND."
  (max 1 (truncate
          (pcase kind
            ('request org-media-preview-max-concurrent-requests)
            ('process org-media-preview-max-concurrent-processes)
            (_ 1)))))

(defun org-media-preview--queue-active (kind)
  "Return the active count for queue KIND."
  (pcase kind
    ('request org-media-preview--active-requests)
    ('process org-media-preview--active-processes)
    (_ 0)))

(defun org-media-preview--set-queue-active (kind count)
  "Set queue KIND active COUNT."
  (pcase kind
    ('request (setq org-media-preview--active-requests count))
    ('process (setq org-media-preview--active-processes count))))

(defun org-media-preview--queue-list (kind)
  "Return the queue list for KIND."
  (pcase kind
    ('request org-media-preview--request-queue)
    ('process org-media-preview--process-queue)))

(defun org-media-preview--set-queue-list (kind queue)
  "Set queue KIND to QUEUE."
  (pcase kind
    ('request (setq org-media-preview--request-queue queue))
    ('process (setq org-media-preview--process-queue queue))))

(defun org-media-preview--progress-message ()
  "Show current batch preview progress when enabled."
  (when org-media-preview--progress
    (let ((running (+ org-media-preview--active-requests
                      org-media-preview--active-processes)))
      (when org-media-preview-show-progress
        (message
         "org-media-preview: queued %d, running %d, done %d, failed %d"
         (plist-get org-media-preview--progress :queued)
         running
         (plist-get org-media-preview--progress :done)
         (plist-get org-media-preview--progress :failed)))
      (when (and (>= (plist-get org-media-preview--progress :done)
                     (plist-get org-media-preview--progress :queued))
                 (= running 0))
        (setq org-media-preview--progress nil)))))

(defun org-media-preview--progress-start (total)
  "Start batch progress for TOTAL preview targets."
  (setq org-media-preview--progress
        (list :queued total :done 0 :failed 0))
  (org-media-preview--progress-message))

(defun org-media-preview--progress-finish (&optional failed)
  "Record one finished preview.  When FAILED is non-nil, count it as failed."
  (when org-media-preview--progress
    (cl-incf (plist-get org-media-preview--progress :done))
    (when failed
      (cl-incf (plist-get org-media-preview--progress :failed)))
    (org-media-preview--progress-message)))

(defun org-media-preview--finish-target (ov &optional failed)
  "Record OV's preview target as finished once.
When FAILED is non-nil, count the target as failed."
  (when (and org-media-preview--progress
             (overlayp ov)
             (not (overlay-get ov 'org-media-preview-progress-finished)))
    (overlay-put ov 'org-media-preview-progress-finished t)
    (org-media-preview--progress-finish failed)))

(defun org-media-preview--enqueue-work (kind ov generation function)
  "Enqueue FUNCTION as KIND work for OV and GENERATION."
  (org-media-preview--set-queue-list
   kind
   (append (org-media-preview--queue-list kind)
           (list (list :overlay ov
                       :generation generation
                       :function function))))
  (org-media-preview--run-queue kind)
  t)

(defun org-media-preview--finish-work (kind &optional _failed)
  "Mark one KIND work item finished."
  (org-media-preview--set-queue-active
   kind (max 0 (1- (org-media-preview--queue-active kind))))
  (org-media-preview--run-queue kind)
  (org-media-preview--progress-message))

(defun org-media-preview--run-queue (kind)
  "Run queued work for KIND up to its concurrency limit."
  (while (and (< (org-media-preview--queue-active kind)
                 (org-media-preview--queue-limit kind))
              (org-media-preview--queue-list kind))
    (let* ((item (car (org-media-preview--queue-list kind)))
           (ov (plist-get item :overlay))
           (generation (plist-get item :generation))
           (function (plist-get item :function)))
      (org-media-preview--set-queue-list
       kind (cdr (org-media-preview--queue-list kind)))
      (if (not (org-media-preview--overlay-live-p ov generation))
          (org-media-preview--progress-finish t)
        (org-media-preview--set-queue-active
         kind (1+ (org-media-preview--queue-active kind)))
        (condition-case err
            (funcall function)
          (error
           (org-media-preview--set-status
            ov 'queue-error (error-message-string err))
           (org-media-preview--finish-work kind t)))))))

(defun org-media-preview--retry-limit ()
  "Return the configured retry limit as a non-negative integer."
  (max 0 (truncate org-media-preview-retry-count)))

(defun org-media-preview--retry-delay ()
  "Return the configured retry delay as a non-negative number."
  (max 0 org-media-preview-retry-delay))

(defun org-media-preview--retry-attempts (ov key)
  "Return retry attempts recorded on OV for KEY."
  (or (alist-get key (overlay-get ov 'org-media-preview-retry-counts))
      0))

(defun org-media-preview--set-retry-attempts (ov key attempts)
  "Record ATTEMPTS on OV for retry KEY."
  (let ((counts (copy-sequence
                 (overlay-get ov 'org-media-preview-retry-counts))))
    (setf (alist-get key counts) attempts)
    (overlay-put ov 'org-media-preview-retry-counts counts)))

(defun org-media-preview--cancel-retry-timers (ov)
  "Cancel retry timers associated with OV."
  (dolist (timer (overlay-get ov 'org-media-preview-retry-timers))
    (when (timerp timer)
      (cancel-timer timer)))
  (overlay-put ov 'org-media-preview-retry-timers nil))

(defun org-media-preview--schedule-retry (ov key description function)
  "Schedule FUNCTION to retry KEY for OV.
DESCRIPTION is used for debug logging.  Return non-nil when a retry was
scheduled."
  (when (overlay-buffer ov)
    (let* ((limit (org-media-preview--retry-limit))
           (attempts (org-media-preview--retry-attempts ov key))
           (next-attempt (1+ attempts)))
      (when (< attempts limit)
        (org-media-preview--set-retry-attempts ov key next-attempt)
        (org-media-preview--debug
         "retrying %s attempt %d/%d" description next-attempt limit)
        (let (timer)
          (setq timer
                (run-at-time
                 (org-media-preview--retry-delay) nil
                 (lambda ()
                   (when (overlay-buffer ov)
                     (overlay-put
                      ov 'org-media-preview-retry-timers
                      (delq timer
                            (overlay-get
                             ov 'org-media-preview-retry-timers)))
                     (condition-case err
                         (funcall function)
                       (error
                        (org-media-preview--debug
                         "retry %s failed: %s"
                         description (error-message-string err))
                        (when (overlay-buffer ov)
                          (org-media-preview--put-text
                           ov
                           (format "[preview retry error: %s]"
                                   (error-message-string err))
                           'org-media-preview-placeholder)
                          (org-media-preview--finish-target ov t))))))))
          (overlay-put ov 'org-media-preview-retry-timers
                       (cons timer
                             (overlay-get
                              ov 'org-media-preview-retry-timers))))
        t))))

(defun org-media-preview--timeout-error-p (error)
  "Return non-nil when ERROR is a URL timeout error."
  (eq (car-safe error) 'timeout))

(defun org-media-preview--url-extension (url)
  "Return URL's lowercase file extension, or nil."
  (let* ((without-query (replace-regexp-in-string "[?#].*\\'" "" url))
         (extension (file-name-extension without-query)))
    (when extension
      (downcase extension))))

(defun org-media-preview--extension-member-p (url extensions)
  "Return non-nil when URL has an extension in EXTENSIONS."
  (when-let* ((extension (org-media-preview--url-extension url)))
    (member extension extensions)))

(defun org-media-preview-image-url-p (url)
  "Return non-nil when URL looks like a direct image URL."
  (org-media-preview--extension-member-p
   url org-media-preview-image-extensions))

(defun org-media-preview-direct-video-url-p (url)
  "Return non-nil when URL looks like a direct video URL."
  (org-media-preview--extension-member-p
   url org-media-preview-video-extensions))

(defun org-media-preview-video-page-url-p (url)
  "Return non-nil when URL looks like a known video page."
  (and org-media-preview-known-video-host-regexp
       (string-match-p org-media-preview-known-video-host-regexp url)))

(defun org-media-preview-video-url-p (url)
  "Return non-nil when URL looks like a video URL."
  (or (org-media-preview-direct-video-url-p url)
      (org-media-preview-video-page-url-p url)))

(defun org-media-preview--content-type-image-p (content-type)
  "Return non-nil when CONTENT-TYPE is an image MIME type."
  (and content-type
       (string-match-p "\\`image/" (downcase content-type))))

(defun org-media-preview--content-type-video-p (content-type)
  "Return non-nil when CONTENT-TYPE is a video MIME type."
  (and content-type
       (string-match-p "\\`\\(?:video/\\|application/\\(?:vnd\\.apple\\.mpegurl\\|x-mpegurl\\)\\)"
                       (downcase content-type))))

(defun org-media-preview--link-url (link &optional path)
  "Return absolute URL for Org LINK.
When PATH is non-nil, use it instead of LINK's `:path' property."
  (let ((type (org-element-property :type link))
        (path (or path (org-element-property :path link))))
    (cond
     ((not path) nil)
     ((string-match-p "\\`[[:alpha:]][[:alnum:]+.-]*:" path) path)
     (type (concat type ":" path)))))

(defun org-media-preview--http-link-p (link)
  "Return non-nil when LINK is an HTTP(S) Org link element."
  (and (eq (car-safe link) 'link)
       (member (org-element-property :type link) '("http" "https"))))

(defun org-media-preview--link-at-point ()
  "Return HTTP(S) Org link at point, or nil."
  (let ((context (org-element-context)))
    (when (org-media-preview--http-link-p context)
      context)))

(defun org-media-preview--link-bounds (link)
  "Return overlay bounds for LINK."
  (let ((beg (org-element-property :begin link))
        (end (copy-marker (org-element-property :end link))))
    (save-excursion
      (goto-char end)
      (unless (bolp)
        (skip-chars-backward " \t"))
      (cons beg (point)))))

(defun org-media-preview--register-overlay (ov url kind)
  "Register OV as a preview overlay for URL of KIND."
  (overlay-put ov 'org-media-preview-overlay t)
  (overlay-put ov 'org-media-preview-url url)
  (overlay-put ov 'org-media-preview-kind kind)
  (cl-pushnew ov org-media-preview--overlays)
  (when (boundp 'org-link-preview-overlays)
    (cl-pushnew ov org-link-preview-overlays)))

(defmacro org-media-preview--with-silent-buffer-changes (&rest body)
  "Run BODY without recording undo or changing modification state."
  `(let ((modified (buffer-modified-p))
         (buffer-undo-list t)
         (inhibit-read-only t))
     (unwind-protect
         (progn ,@body)
       (set-buffer-modified-p modified))))

(defun org-media-preview--cleanup-process (proc)
  "Cancel timers and kill buffers associated with PROC."
  (when-let* ((timer (process-get proc 'org-media-preview-timer)))
    (cancel-timer timer))
  (dolist (buffer (process-get proc 'org-media-preview-buffers))
    (when (buffer-live-p buffer)
      (kill-buffer buffer)))
  (when (process-get proc 'org-media-preview-work-active)
    (process-put proc 'org-media-preview-work-active nil)
    (org-media-preview--finish-work
     'process (process-get proc 'org-media-preview-failed))))

(defun org-media-preview--delete-overlay (ov)
  "Delete preview overlay OV and associated process state."
  (org-media-preview--finish-target ov t)
  (org-media-preview--cancel-retry-timers ov)
  (org-media-preview--remove-overlay-waiters ov)
  (org-media-preview--clear-rendering ov)
  (when-let* ((proc (overlay-get ov 'org-media-preview-process)))
    (when (process-live-p proc)
      (delete-process proc))
    (org-media-preview--cleanup-process proc))
  (setq org-media-preview--overlays (delq ov org-media-preview--overlays))
  (when (boundp 'org-link-preview-overlays)
    (setq org-link-preview-overlays (delq ov org-link-preview-overlays)))
  (delete-overlay ov))

(defun org-media-preview--remove-overlay-waiters (ov)
  "Remove queued image waiters for OV."
  (maphash
   (lambda (url waiters)
     (let ((remaining
            (cl-remove-if
             (lambda (waiter)
               (eq (plist-get waiter :overlay) ov))
             waiters)))
       (if remaining
           (puthash url remaining org-media-preview--image-inflight)
         (remhash url org-media-preview--image-inflight))))
   org-media-preview--image-inflight))

(defun org-media-preview--clear-range (beg end)
  "Clear preview overlays.
When BEG and END are non-nil, only clear overlays in the current buffer that
overlap that range.  Otherwise, clear all `org-media-preview' overlays."
  (dolist (ov (copy-sequence org-media-preview--overlays))
    (when (and (overlay-buffer ov)
               (or (not (and beg end))
                   (and (eq (overlay-buffer ov) (current-buffer))
                        (org-media-preview--overlay-overlaps-range-p ov beg end))))
      (org-media-preview--delete-overlay ov))))

(defun org-media-preview--range-overlaps-p (a-beg a-end b-beg b-end)
  "Return non-nil when A-BEG..A-END overlaps B-BEG..B-END."
  (and a-beg a-end b-beg b-end
       (<= a-beg b-end)
       (<= b-beg a-end)))

(defun org-media-preview--overlay-overlaps-range-p (ov beg end)
  "Return non-nil when OV or its preview text overlaps BEG..END."
  (or (org-media-preview--range-overlaps-p
       (overlay-start ov) (overlay-end ov) beg end)
      (org-media-preview--range-overlaps-p
       (org-media-preview--preview-start ov)
       (org-media-preview--preview-end ov)
       beg end)))

(defun org-media-preview--flush-image (image)
  "Flush IMAGE when it is an Emacs image spec."
  (when (and image
             (if (fboundp 'imagep)
                 (imagep image)
               (eq (car-safe image) 'image)))
    (image-flush image)))

(defun org-media-preview--flush-overlay-images (ov)
  "Flush images currently associated with OV."
  (let ((display-overlay (overlay-get ov 'org-media-preview-display-overlay)))
    (dolist (image (list (overlay-get ov 'display)
                         (overlay-get ov 'org-media-preview-image)
                         (and (overlayp display-overlay)
                              (overlay-get display-overlay 'display))))
      (org-media-preview--flush-image image))))

(defun org-media-preview--delete-display-overlay (ov)
  "Delete OV's child display overlay, if present."
  (when-let* ((display-overlay
               (overlay-get ov 'org-media-preview-display-overlay)))
    (when (overlayp display-overlay)
      (delete-overlay display-overlay))
    (overlay-put ov 'org-media-preview-display-overlay nil)))

(defun org-media-preview--clear-marker-property (ov property)
  "Clear marker stored on OV under PROPERTY."
  (when-let* ((marker (overlay-get ov property)))
    (when (markerp marker)
      (set-marker marker nil))
    (overlay-put ov property nil)))

(defun org-media-preview--preview-content-start (ov)
  "Return OV's preview content start, or nil."
  (when-let* ((marker (overlay-get ov 'org-media-preview-content-start-marker)))
    (and (marker-buffer marker) (marker-position marker))))

(defun org-media-preview--preview-content-end (ov)
  "Return OV's preview content end, or nil."
  (when-let* ((marker (overlay-get ov 'org-media-preview-content-end-marker)))
    (and (marker-buffer marker) (marker-position marker))))

(defun org-media-preview--preview-content-bounds (ov)
  "Return cons cell of OV's preview content bounds, or nil."
  (when-let* ((start (org-media-preview--preview-content-start ov))
              (end (org-media-preview--preview-content-end ov)))
    (cons start end)))

(defun org-media-preview--preview-start (ov)
  "Return OV's preview region start, or nil."
  (when-let* ((marker (overlay-get ov 'org-media-preview-start-marker)))
    (and (marker-buffer marker) (marker-position marker))))

(defun org-media-preview--preview-end (ov)
  "Return OV's preview region end, or nil."
  (when-let* ((marker (overlay-get ov 'org-media-preview-end-marker)))
    (and (marker-buffer marker) (marker-position marker))))

(defun org-media-preview--preview-point-p (ov position)
  "Return non-nil when POSITION is inside OV's preview region."
  (when-let* ((start (org-media-preview--preview-start ov))
              (end (org-media-preview--preview-end ov)))
    (and (<= start position)
         (< position end))))

(defun org-media-preview--capture-window-points (buffer ov)
  "Capture point markers for windows displaying BUFFER.
If a window point is inside OV's current preview region, capture OV's source
position instead so replacing the preview does not leave point on the image."
  (mapcar
   (lambda (window)
     (let* ((position (window-point window))
            (target (if (org-media-preview--preview-point-p ov position)
                        (overlay-start ov)
                      position)))
       (cons window (copy-marker target nil))))
   (get-buffer-window-list buffer nil t)))

(defun org-media-preview--restore-window-points (window-points)
  "Restore WINDOW-POINTS captured by `org-media-preview--capture-window-points'."
  (dolist (entry window-points)
    (pcase-let ((`(,window . ,marker) entry))
      (when (and (window-live-p window)
                 (markerp marker)
                 (marker-buffer marker))
        (set-window-point window marker))
      (when (markerp marker)
        (set-marker marker nil)))))

(defun org-media-preview--delete-preview-region (ov)
  "Delete temporary preview text associated with OV."
  (let ((start-marker (overlay-get ov 'org-media-preview-start-marker))
        (end-marker (overlay-get ov 'org-media-preview-end-marker)))
    (when (and (markerp start-marker)
               (markerp end-marker)
               (marker-buffer start-marker)
               (eq (marker-buffer start-marker) (marker-buffer end-marker)))
      (with-current-buffer (marker-buffer start-marker)
        (org-media-preview--with-silent-buffer-changes
          (delete-region start-marker end-marker))))
    (when (markerp start-marker)
      (set-marker start-marker nil))
    (when (markerp end-marker)
      (set-marker end-marker nil))
    (overlay-put ov 'org-media-preview-start-marker nil)
    (overlay-put ov 'org-media-preview-end-marker nil)
    (org-media-preview--clear-marker-property
     ov 'org-media-preview-content-start-marker)
    (org-media-preview--clear-marker-property
     ov 'org-media-preview-content-end-marker)))

(defun org-media-preview--clear-rendering (ov)
  "Clear visual rendering properties from OV."
  (org-media-preview--flush-overlay-images ov)
  (org-media-preview--delete-display-overlay ov)
  (org-media-preview--delete-preview-region ov)
  (overlay-put ov 'display nil)
  (overlay-put ov 'after-string nil)
  (overlay-put ov 'org-media-preview-image nil))

(defun org-media-preview--preview-properties (url keymap help)
  "Return text properties for preview text with URL, KEYMAP, and HELP."
  (append
   (list 'org-media-preview-preview t
         'org-media-preview-url url
         'read-only t
         'help-echo help)
   (when keymap
     (list 'keymap keymap
           'mouse-face 'highlight))))

(defun org-media-preview--insert-preview (ov content &optional url keymap help)
  "Insert keyboard-reachable preview CONTENT associated with OV.
URL, KEYMAP, and HELP are installed as text properties on CONTENT."
  (when-let* ((buffer (overlay-buffer ov)))
    (let ((window-points
           (org-media-preview--capture-window-points buffer ov)))
      (unwind-protect
          (with-current-buffer buffer
            (org-media-preview--clear-rendering ov)
            (add-hook 'before-save-hook #'org-media-preview--before-save nil t)
            (save-excursion
              (let (content-start-marker content-end-marker)
                (org-media-preview--with-silent-buffer-changes
                  (goto-char (overlay-end ov))
                  (let* ((line-end (line-end-position))
                         (has-newline (eq (char-after line-end) ?\n))
                         (insert-point (if has-newline (1+ line-end) line-end)))
                    (goto-char insert-point)
                    (let ((start-marker (copy-marker (point) nil)))
                      (unless has-newline
                        (insert "\n"))
                      (let ((content-start (point)))
                        (insert content)
                        (setq content-start-marker (copy-marker content-start nil)
                              content-end-marker (copy-marker (point) t))
                        (add-text-properties
                         content-start (point)
                         (org-media-preview--preview-properties
                          url keymap help)))
                      (insert "\n")
                      (let ((end-marker (copy-marker (point) nil)))
                        (overlay-put ov 'org-media-preview-start-marker
                                     start-marker)
                        (overlay-put ov 'org-media-preview-end-marker end-marker)
                        (overlay-put ov 'org-media-preview-content-start-marker
                                     content-start-marker)
                        (overlay-put ov 'org-media-preview-content-end-marker
                                     content-end-marker)))))
                (cons content-start-marker content-end-marker))))
        (org-media-preview--restore-window-points window-points)))))

(defun org-media-preview--before-save ()
  "Clear temporary previews in the current buffer before saving."
  (org-media-preview-clear (point-min) (point-max)))

;;;###autoload
(defun org-media-preview-clear (&optional beg end)
  "Clear temporary media previews.
When BEG and END are non-nil, only clear previews overlapping that range."
  (interactive (when (use-region-p)
                 (list (region-beginning) (region-end))))
  (org-media-preview--clear-range beg end))

(defun org-media-preview--put-text (ov text face &optional keymap url kind)
  "Display TEXT with FACE in OV.
When KEYMAP is non-nil, install it as the overlay keymap.  URL and KIND update
the overlay metadata."
  (when (overlay-buffer ov)
    (when url
      (overlay-put ov 'org-media-preview-url url))
    (when kind
      (overlay-put ov 'org-media-preview-kind kind))
    (org-media-preview--insert-preview
     ov (propertize text 'face face) url keymap
     (if keymap "mouse-1 or RET: play video" "temporary media preview"))
    (overlay-put ov 'face 'default)
    (overlay-put ov 'help-echo
                 (if keymap "mouse-1 or RET: play video" "temporary media preview"))
    (overlay-put ov 'mouse-face (and keymap 'highlight))
    (overlay-put ov 'keymap keymap)))

(defun org-media-preview--put-loading (ov text)
  "Display loading TEXT in OV."
  (org-media-preview--put-text
   ov text 'org-media-preview-placeholder nil nil nil))

(defun org-media-preview--put-video-placeholder (ov url &optional reason failed)
  "Display a video play placeholder in OV for URL.
Optional REASON is appended as dim text.  When FAILED is non-nil, record a
thumbnail failure while keeping the video playable."
  (org-media-preview--set-status
   ov (if failed 'thumbnail-failure 'video-placeholder)
   (or reason "playable video placeholder"))
  (org-media-preview--put-text
   ov
   (concat "[play video with " org-media-preview-video-player "]"
           (when reason
             (concat " " reason)))
   'org-media-preview-video
   org-media-preview-video-map
   url
   'video)
  (org-media-preview--finish-target ov failed))

(defun org-media-preview--put-image-failure (ov url playable message)
  "Display image failure MESSAGE in OV.
When PLAYABLE is non-nil, keep OV usable as a video play placeholder for URL."
  (org-media-preview--set-status
   ov (if playable 'thumbnail-failure 'image-failure) message)
  (if playable
      (org-media-preview--put-video-placeholder
       ov url (format "(thumbnail unavailable: %s)" message) t)
    (org-media-preview--put-text
     ov (format "[image unavailable: %s]" message)
     'org-media-preview-placeholder)
    (org-media-preview--finish-target ov t)))

(defun org-media-preview--discard-preview (ov format-string &rest args)
  "Delete OV and log FORMAT-STRING with ARGS for a non-previewable target."
  (let ((message (apply #'format format-string args)))
    (org-media-preview--set-status ov 'discarded message)
    (org-media-preview--finish-target ov t)
    (if org-media-preview-debug
        (org-media-preview--put-text
         ov (format "[preview unavailable: %s]" message)
         'org-media-preview-placeholder)
      (when (overlay-buffer ov)
        (org-media-preview--delete-overlay ov)))))

(defun org-media-preview--header-end ()
  "Return the buffer position after HTTP headers in the current URL buffer."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward "\r?\n\r?\n" nil t)
      (point))))

(defun org-media-preview--header-value (name)
  "Return HTTP header NAME from the current URL buffer."
  (let ((case-fold-search t)
        (limit (or (org-media-preview--header-end) (point-min))))
    (save-excursion
      (goto-char (point-min))
      (when (re-search-forward
             (concat "^" (regexp-quote name) ":[ \t]*\\([^;\r\n]+\\)")
             limit t)
        (string-trim (match-string 1))))))

(defun org-media-preview--response-body ()
  "Return current URL buffer body as a binary string."
  (when-let* ((start (org-media-preview--header-end)))
    (let ((data (buffer-substring-no-properties start (point-max))))
      (if (multibyte-string-p data)
          (encode-coding-string data 'binary)
        data))))

(defun org-media-preview--image-result-from-response (status url)
  "Return an image fetch result for STATUS and URL.
This function reads response headers and body from the current buffer."
  (if-let* ((error (plist-get status :error)))
      (list :status 'error
            :reason (if (org-media-preview--timeout-error-p error)
                        'request-timeout
                      'request-error)
            :message (format "%s" error))
    (let ((content-type (org-media-preview--header-value "Content-Type")))
      (org-media-preview--debug
       "image response for %s content-type=%s"
       url (or content-type "missing"))
      (cond
       ((and content-type
             (not (org-media-preview--content-type-image-p content-type)))
        (list :status 'error
              :reason 'not-image
              :message (format "not an image: %s" content-type)))
       ((not (display-graphic-p))
        (list :status 'error
              :reason 'not-graphical
              :message "graphical display required"))
       (t
        (let ((data (org-media-preview--response-body)))
          (if (not data)
              (list :status 'error
                    :reason 'empty-response
                    :message "no response body")
            (list :status 'ok
                  :data data
                  :content-type content-type
                  :type (org-media-preview--image-type-from-content-type
                         content-type)))))))))

(defun org-media-preview--render-image-result
    (ov generation fetch-url display-url link playable result)
  "Render image RESULT into OV if GENERATION is current.
FETCH-URL is the retrieved URL.  DISPLAY-URL is the URL stored on the preview."
  (when (org-media-preview--overlay-live-p ov generation)
    (pcase (plist-get result :status)
      ('ok
       (condition-case err
           (let* ((data (plist-get result :data))
                  (type (plist-get result :type))
                  (content-type (plist-get result :content-type))
                  (image
                   (if playable
                       (org-media-preview--create-video-thumbnail-image
                        data type link content-type)
                     (org-media-preview--create-image data type link))))
             (org-media-preview--debug
              "created %s preview image for %s from %d bytes type=%s"
              (if playable "video thumbnail" "image")
              fetch-url (length data) (or type "auto"))
             (org-media-preview--put-image
              ov image display-url
              (if playable 'video-thumbnail 'image)
              (and playable org-media-preview-video-map))
             (org-media-preview--set-status ov 'ok "preview rendered"))
         (error
          (org-media-preview--set-status
           ov 'image-decode-error (error-message-string err))
          (org-media-preview--put-image-failure
           ov display-url playable (error-message-string err)))))
      (_
       (let ((reason (plist-get result :reason))
             (message (plist-get result :message)))
         (org-media-preview--set-status ov reason message)
         (unless (and (eq reason 'request-timeout)
                      (org-media-preview--schedule-retry
                       ov 'image (format "image request for %s" fetch-url)
                       (lambda ()
                         (org-media-preview--start-image-fetch
                          ov fetch-url link playable))))
           (org-media-preview--put-image-failure
            ov display-url playable message)))))))

(defun org-media-preview--parse-width-token (token)
  "Return integer width parsed from TOKEN, or nil."
  (when (and token (string-match "\\`\\([0-9]+\\)\\(?:px\\)?\\'" token))
    (string-to-number (match-string 1 token))))

(defun org-media-preview--attribute-width (line)
  "Return image width parsed from Org attribute LINE, or nil."
  (when (string-match "\\(?:\\`\\|[[:space:]]\\):width[[:space:]]+\\([^[:space:]]+\\)"
                      line)
    (org-media-preview--parse-width-token (match-string 1 line))))

(defun org-media-preview--org-image-width (link)
  "Return inline image width declared near LINK, or nil.
This supports integer widths from `#+ATTR_ORG: :width 320' and `320px'
without depending on Org private helper functions."
  (cl-loop for element = link then (org-element-property :parent element)
           while element
           for lines = (org-element-property :attr_org element)
           thereis (cl-loop for line in lines
                            thereis (org-media-preview--attribute-width line))))

(defun org-media-preview--image-type-from-content-type (content-type)
  "Return Emacs image type symbol matching CONTENT-TYPE, or nil."
  (when content-type
    (pcase (downcase (string-trim content-type))
      ((or "image/jpeg" "image/jpg" "image/pjpeg") 'jpeg)
      ("image/png" 'png)
      ("image/gif" 'gif)
      ("image/svg+xml" 'svg)
      ("image/webp" 'webp)
      ("image/avif" 'avif)
      ("image/tiff" 'tiff)
      ("image/bmp" 'bmp)
      ("image/x-xbitmap" 'xbm)
      ("image/x-xpixmap" 'xpm)
      (_ nil))))

(defun org-media-preview--content-type-for-image-type (type)
  "Return MIME content type for Emacs image TYPE, or nil."
  (pcase type
    ('jpeg "image/jpeg")
    ('png "image/png")
    ('gif "image/gif")
    ('svg "image/svg+xml")
    ('webp "image/webp")
    ('avif "image/avif")
    ('tiff "image/tiff")
    ('bmp "image/bmp")
    ('xbm "image/x-xbitmap")
    ('xpm "image/x-xpixmap")
    (_ nil)))

(defun org-media-preview--image-spec-type (image)
  "Return image type from Emacs image spec IMAGE, or nil."
  (when (eq (car-safe image) 'image)
    (plist-get (cdr image) :type)))

(defun org-media-preview--safe-create-image (data type data-p &rest props)
  "Create an image from DATA safely.
TYPE, DATA-P, and PROPS are passed to `create-image'.  Return nil instead of
signaling when Emacs cannot create the image."
  (condition-case err
      (apply #'create-image data type data-p props)
    (error
     (org-media-preview--debug
      "create-image failed type=%s: %s" type (error-message-string err))
     nil)))

(defun org-media-preview--create-image (data &optional type link)
  "Create an image from DATA.
Optional TYPE is passed to `create-image'.  LINK may contain Org width
attributes."
  (let ((width (org-media-preview--org-image-width link))
        args)
    (when width
      (setq args (append args (list :width width))))
    (when org-media-preview-max-width
      (setq args (append args (list :max-width org-media-preview-max-width))))
    (when org-media-preview-max-height
      (setq args (append args (list :max-height org-media-preview-max-height))))
    (or (apply #'org-media-preview--safe-create-image data type t args)
        (and type
             (apply #'org-media-preview--safe-create-image data nil t args)))))

(defun org-media-preview--image-pixel-size (image)
  "Return display pixel size of IMAGE as cons cell, or nil."
  (when (display-graphic-p)
    (condition-case err
        (pcase-let ((`(,width . ,height) (image-size image t)))
          (let ((width (round width))
                (height (round height)))
            (and (> width 0)
                 (> height 0)
                 (cons width height))))
      (error
       (org-media-preview--debug
        "image size lookup failed: %s" (error-message-string err))
       nil))))

(defun org-media-preview--video-thumbnail-content-type
    (type content-type cover-image)
  "Return MIME type for thumbnail DATA.
TYPE is the requested Emacs image type, CONTENT-TYPE is the HTTP content type,
and COVER-IMAGE is the created image spec."
  (or (and content-type
           (org-media-preview--content-type-image-p content-type)
           (downcase (string-trim content-type)))
      (org-media-preview--content-type-for-image-type type)
      (org-media-preview--content-type-for-image-type
       (org-media-preview--image-spec-type cover-image))))

(defun org-media-preview--video-thumbnail-play-svg
    (data content-type width height)
  "Return SVG DATA for a video thumbnail with a centered play mark."
  (let* ((encoded (base64-encode-string data t))
         (short-side (min width height))
         (radius (max 26.0 (min 58.0 (* short-side 0.14))))
         (center-x (/ width 2.0))
         (center-y (/ height 2.0))
         (left (- center-x (* radius 0.25)))
         (right (+ center-x (* radius 0.45)))
         (top (- center-y (* radius 0.48)))
         (bottom (+ center-y (* radius 0.48))))
    (format
     (concat
      "<svg xmlns=\"http://www.w3.org/2000/svg\" "
      "width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\">"
      "<image href=\"data:%s;base64,%s\" x=\"0\" y=\"0\" "
      "width=\"%d\" height=\"%d\" preserveAspectRatio=\"xMidYMid meet\"/>"
      "<circle cx=\"%.2f\" cy=\"%.2f\" r=\"%.2f\" "
      "fill=\"#111827\" opacity=\"0.58\"/>"
      "<polygon points=\"%.2f,%.2f %.2f,%.2f %.2f,%.2f\" "
      "fill=\"#ffffff\"/>"
      "</svg>")
     width height width height content-type encoded width height
     center-x center-y radius
     left top left bottom right center-y)))

(defun org-media-preview--create-video-play-overlay-image
    (data type _link content-type cover-image)
  "Return COVER-IMAGE with a centered play mark, or nil on failure.
DATA is original thumbnail data.  TYPE, LINK, and CONTENT-TYPE describe the
original thumbnail.  COVER-IMAGE is the already-created image spec."
  (when (and org-media-preview-video-thumbnail-play-overlay
             (image-type-available-p 'svg))
    (when-let* ((size (org-media-preview--image-pixel-size cover-image))
                (mime (org-media-preview--video-thumbnail-content-type
                       type content-type cover-image)))
      (let* ((svg (org-media-preview--video-thumbnail-play-svg
                   data mime (car size) (cdr size)))
             (image (org-media-preview--safe-create-image svg 'svg t)))
        (and (org-media-preview--image-displayable-p image)
             image)))))

(defun org-media-preview--find-executable (command)
  "Return executable path for COMMAND, or nil."
  (when command
    (if (file-name-directory command)
        (and (file-executable-p command) command)
      (or (executable-find command)
          (cl-find-if
           #'file-executable-p
           (mapcar (lambda (directory)
                     (expand-file-name command directory))
                   '("/opt/homebrew/bin" "/usr/local/bin" "/usr/bin" "/bin")))))))

(defun org-media-preview--create-video-thumbnail-image
    (data &optional type link content-type)
  "Create a video thumbnail image from original cover DATA.
Optional TYPE and LINK are passed to `org-media-preview--create-image'.  When
possible, compose a centered play mark over the cover image."
  (when-let* ((cover-image (org-media-preview--create-image data type link)))
    (or (org-media-preview--create-video-play-overlay-image
         data type link content-type cover-image)
        cover-image)))

(defun org-media-preview--image-displayable-p (image)
  "Return non-nil when IMAGE can be displayed in the current frame."
  (and image
       (or (not (display-graphic-p))
           (condition-case err
               (let ((size (image-size image t)))
                 (and (consp size)
                      (> (car size) 0)
                      (> (cdr size) 0)))
             (error
              (org-media-preview--debug
               "image display validation failed: %s"
               (error-message-string err))
              nil)))))

(defun org-media-preview--install-image-overlay (ov image url keymap help)
  "Install IMAGE as a child display overlay for OV's preview content.
URL, KEYMAP, and HELP are installed on the child overlay."
  (when-let* ((buffer (overlay-buffer ov))
              (bounds (org-media-preview--preview-content-bounds ov)))
    (let ((display-overlay (make-overlay (car bounds) (cdr bounds)
                                         buffer nil t)))
      (overlay-put display-overlay 'org-media-preview-display-overlay t)
      (overlay-put display-overlay 'display image)
      (overlay-put display-overlay 'priority 1000)
      (overlay-put display-overlay 'evaporate t)
      (overlay-put display-overlay 'org-media-preview-url url)
      (overlay-put display-overlay 'help-echo help)
      (when keymap
        (overlay-put display-overlay 'keymap keymap)
        (overlay-put display-overlay 'mouse-face 'highlight))
      (overlay-put ov 'org-media-preview-display-overlay display-overlay)
      display-overlay)))

(defun org-media-preview--put-image (ov image url kind &optional keymap)
  "Display IMAGE in OV for URL as KIND.
Optional KEYMAP makes the image clickable."
  (when (overlay-buffer ov)
    (if (not (org-media-preview--image-displayable-p image))
        (org-media-preview--put-image-failure
         ov url keymap "cannot create image")
      (image-flush image)
      (let ((help (if keymap
                      "mouse-1 or RET: play video"
                    "temporary image preview")))
        (org-media-preview--insert-preview
         ;; Use a non-ASCII space: it has width for image replacement, but Org
         ;; indentation fontification does not treat it as leading [ \t].
         ov (string #xa0) url keymap help)
        (unless (org-media-preview--install-image-overlay
                 ov image url keymap help)
          (org-media-preview--put-image-failure
           ov url keymap "cannot install image overlay")))
      (overlay-put ov 'org-media-preview-image image)
      (overlay-put ov 'face 'default)
      (overlay-put ov 'org-media-preview-url url)
      (overlay-put ov 'org-media-preview-kind kind)
      (overlay-put ov 'help-echo
                   (if keymap "mouse-1 or RET: play video" "temporary image preview"))
      (overlay-put ov 'mouse-face (and keymap 'highlight))
      (overlay-put ov 'keymap keymap)
      (org-media-preview--finish-target ov))))

(defun org-media-preview--request-headers ()
  "Return HTTP headers used by `org-media-preview'."
  (when org-media-preview-user-agent
    `(("User-Agent" . ,org-media-preview-user-agent))))

(defun org-media-preview--url-live-buffer (state)
  "Return a live URL retrieval buffer from STATE, or nil."
  (cl-find-if #'buffer-live-p (plist-get state :buffers)))

(defun org-media-preview--url-dispatch (state callback status cbargs)
  "Run CALLBACK for URL retrieval STATE with STATUS and CBARGS."
  (if-let* ((buffer (org-media-preview--url-live-buffer state)))
      (with-current-buffer buffer
        (apply callback status cbargs))
    (with-temp-buffer
      (apply callback status cbargs))))

(defun org-media-preview--url-timeout (state callback cbargs)
  "Handle timeout for URL retrieval STATE.
CALLBACK and CBARGS are the original request callback and arguments."
  (unless (plist-get state :done)
    (plist-put state :done t)
    (dolist (buffer (plist-get state :buffers))
      (when (buffer-live-p buffer)
        (when-let* ((proc (get-buffer-process buffer)))
          (delete-process proc))))
    (org-media-preview--url-dispatch
     state callback
     (list :error '(timeout . "URL retrieval timed out"))
     cbargs)))

(defun org-media-preview--url-callback (status state callback cbargs)
  "Cancel timeout and dispatch URL retrieval STATUS for STATE."
  (if (plist-get state :done)
      (when (buffer-live-p (current-buffer))
        (kill-buffer (current-buffer)))
    (plist-put state :done t)
    (when-let* ((timer (plist-get state :timer)))
      (cancel-timer timer))
    (apply callback status cbargs)))

(defun org-media-preview--url-retrieve (url callback cbargs)
  "Retrieve URL asynchronously and call CALLBACK with CBARGS.
This wrapper adds `org-media-preview-request-timeout' support around
`url-retrieve'."
  (let* ((state (list :done nil :timer nil :buffers nil))
         (timer (run-at-time org-media-preview-request-timeout nil
                             #'org-media-preview--url-timeout
                             state callback cbargs)))
    (plist-put state :timer timer)
    (condition-case err
        (let ((buffer (url-retrieve url #'org-media-preview--url-callback
                                    (list state callback cbargs) t t)))
          (when (buffer-live-p buffer)
            (plist-put state :buffers (list buffer)))
          buffer)
      (error
       (plist-put state :done t)
       (cancel-timer timer)
       (signal (car err) (cdr err))))))

(defun org-media-preview--image-callback
    (status ov url link playable &optional generation display-url)
  "Handle URL image retrieval STATUS for OV, URL, LINK.
When PLAYABLE is non-nil, install the video keymap on the resulting image."
  (let ((result (org-media-preview--image-result-from-response status url)))
    (when (eq (plist-get result :status) 'ok)
      (puthash url result org-media-preview--image-cache))
    (org-media-preview--render-image-result
     ov (or generation (overlay-get ov 'org-media-preview-generation))
     url (or display-url url) link playable result))
  (when (buffer-live-p (current-buffer))
    (kill-buffer (current-buffer))))

(defun org-media-preview--image-inflight-callback (status fetch-url)
  "Handle shared image fetch STATUS for FETCH-URL."
  (unwind-protect
      (let* ((waiters (prog1 (gethash fetch-url org-media-preview--image-inflight)
                        (remhash fetch-url org-media-preview--image-inflight)))
             (result (org-media-preview--image-result-from-response
                      status fetch-url)))
        (when (eq (plist-get result :status) 'ok)
          (puthash fetch-url result org-media-preview--image-cache))
        (dolist (waiter waiters)
          (org-media-preview--render-image-result
           (plist-get waiter :overlay)
           (plist-get waiter :generation)
           fetch-url
           (plist-get waiter :display-url)
           (plist-get waiter :link)
           (plist-get waiter :playable)
           result)))
    (org-media-preview--finish-work
     'request (and (plist-get status :error) t))
    (when (buffer-live-p (current-buffer))
      (kill-buffer (current-buffer)))))

(defun org-media-preview--start-image-fetch
    (ov url link &optional playable generation)
  "Fetch URL as an image and display it in OV.
LINK is the Org link element.  When PLAYABLE is non-nil, the resulting image is
used as a video thumbnail.  If PLAYABLE is a string, it is the URL to play;
otherwise the existing overlay URL is used."
  (let ((display-url (if playable
                         (if (stringp playable)
                             playable
                           (or (overlay-get ov 'org-media-preview-url) url))
                       url)))
    (org-media-preview--register-overlay
     ov display-url (if playable 'video-thumbnail 'image))
    (setq generation
          (or generation
              (overlay-get ov 'org-media-preview-generation)
              (org-media-preview--next-generation)))
    (overlay-put ov 'org-media-preview-generation generation)
    (org-media-preview--debug
     "fetching image %s display-url=%s playable=%s"
     url display-url (if playable "yes" "no"))
    (org-media-preview--put-loading
     ov (if playable "[loading video thumbnail...]" "[loading image...]"))
    (if-let* ((cached (gethash url org-media-preview--image-cache)))
        (progn
          (org-media-preview--render-image-result
           ov generation url display-url link playable cached)
          t)
      (let ((waiter (list :overlay ov
                          :generation generation
                          :display-url display-url
                          :link link
                          :playable playable)))
        (if-let* ((waiters (gethash url org-media-preview--image-inflight)))
            (progn
              (puthash url (cons waiter waiters)
                       org-media-preview--image-inflight)
              t)
          (puthash url (list waiter) org-media-preview--image-inflight)
          (org-media-preview--enqueue-work
           'request ov generation
           (lambda ()
             (condition-case err
                 (let ((url-request-extra-headers
                        (org-media-preview--request-headers))
                       (url-automatic-caching nil))
                   (if (org-media-preview--url-retrieve
                        url #'org-media-preview--image-inflight-callback
                        (list url))
                       t
                     (remhash url org-media-preview--image-inflight)
                     (org-media-preview--put-text
                      ov "[image request failed]"
                      'org-media-preview-placeholder)
                     (org-media-preview--finish-target ov t)
                     (org-media-preview--finish-work 'request t)
                     nil))
               (error
                (remhash url org-media-preview--image-inflight)
                (org-media-preview--set-status
                 ov 'image-request-error (error-message-string err))
                (org-media-preview--put-text
                 ov (format "[image request error: %s]"
                            (error-message-string err))
                 'org-media-preview-placeholder)
                (org-media-preview--finish-target ov t)
                (org-media-preview--finish-work 'request t)
                nil)))))))))

(defun org-media-preview--head-callback (status ov url link generation)
  "Handle URL HEAD retrieval STATUS for OV, URL, LINK."
  (unwind-protect
      (when (org-media-preview--overlay-live-p ov generation)
        (if-let* ((error (plist-get status :error)))
            (progn
              (org-media-preview--set-status
               ov 'probe-error (format "%s" error))
              (org-media-preview--put-text
               ov (format "[media probe failed: %s]" error)
               'org-media-preview-placeholder)
              (org-media-preview--finish-target ov t))
          (let ((content-type (org-media-preview--header-value "Content-Type")))
            (cond
             ((org-media-preview--content-type-image-p content-type)
              (org-media-preview--start-image-fetch ov url link nil generation))
             ((org-media-preview--content-type-video-p content-type)
              (org-media-preview--preview-video ov url link))
             (t
              (org-media-preview--set-status
               ov 'not-media (or content-type "missing content-type"))
              (org-media-preview--put-text
               ov
               (if content-type
                   (format "[not media: %s]" content-type)
                 "[not media]")
               'org-media-preview-placeholder)
              (org-media-preview--finish-target ov t))))))
    (org-media-preview--finish-work
     'request (and (plist-get status :error) t))
    (when (buffer-live-p (current-buffer))
      (kill-buffer (current-buffer)))))

(defun org-media-preview--probe-url (ov url link)
  "Probe unknown URL with HEAD before deciding how to preview it."
  (org-media-preview--register-overlay ov url 'probe)
  (unless (overlay-get ov 'org-media-preview-generation)
    (overlay-put ov 'org-media-preview-generation
                 (org-media-preview--next-generation)))
  (org-media-preview--put-loading ov "[probing media...]")
  (let ((generation (overlay-get ov 'org-media-preview-generation)))
    (org-media-preview--enqueue-work
     'request ov generation
     (lambda ()
       (condition-case err
           (let ((url-request-method "HEAD")
                 (url-request-extra-headers (org-media-preview--request-headers))
                 (url-automatic-caching nil))
             (if (org-media-preview--url-retrieve
                  url #'org-media-preview--head-callback
                  (list ov url link generation))
                 t
               (org-media-preview--set-status
                ov 'probe-error "url-retrieve returned nil")
               (org-media-preview--put-text
                ov "[media probe failed]" 'org-media-preview-placeholder)
               (org-media-preview--finish-target ov t)
               (org-media-preview--finish-work 'request t)
               nil))
         (error
          (org-media-preview--set-status
           ov 'probe-error (error-message-string err))
          (org-media-preview--put-text
           ov (format "[media probe error: %s]" (error-message-string err))
           'org-media-preview-placeholder)
          (org-media-preview--finish-target ov t)
          (org-media-preview--finish-work 'request t)
          nil))))))

(defun org-media-preview--thumbnail-url-from-json (object)
  "Extract the best thumbnail URL from yt-dlp JSON OBJECT."
  (or (alist-get 'thumbnail object)
      (when-let* ((thumbnails (alist-get 'thumbnails object)))
        (car (last (delq nil
                         (mapcar (lambda (thumbnail)
                                   (alist-get 'url thumbnail))
                                 thumbnails)))))))

(defun org-media-preview--yt-dlp-video-format-p (format)
  "Return non-nil when yt-dlp FORMAT describes playable video."
  (let ((url (alist-get 'url format))
        (vcodec (alist-get 'vcodec format)))
    (and (stringp url)
         (not (equal vcodec "none")))))

(defun org-media-preview--yt-dlp-playable-video-p (object)
  "Return non-nil when yt-dlp OBJECT contains playable video evidence."
  (or (when-let* ((url (alist-get 'url object)))
        (and (stringp url)
             (org-media-preview-direct-video-url-p url)))
      (when-let* ((formats (alist-get 'formats object)))
        (seq-some #'org-media-preview--yt-dlp-video-format-p formats))))

(defun org-media-preview--retry-yt-dlp-thumbnail (ov url link command)
  "Retry yt-dlp thumbnail discovery for OV, URL, LINK, and COMMAND."
  (org-media-preview--schedule-retry
   ov 'yt-dlp (format "yt-dlp for %s" url)
   (lambda ()
     (org-media-preview--put-loading ov "[loading video preview...]")
     (org-media-preview--start-yt-dlp-thumbnail ov url link command))))

(defun org-media-preview--retry-ffmpeg-thumbnail (ov url link command)
  "Retry ffmpeg thumbnail extraction for OV, URL, LINK, and COMMAND."
  (org-media-preview--schedule-retry
   ov 'ffmpeg (format "ffmpeg for %s" url)
   (lambda ()
     (org-media-preview--put-loading ov "[loading video preview...]")
     (org-media-preview--start-ffmpeg-thumbnail ov url link command))))

(defun org-media-preview--process-timeout-sentinel (proc label)
  "Kill PROC after timeout and mark it as timed out with LABEL."
  (process-put proc 'org-media-preview-timed-out t)
  (when-let* ((ov (process-get proc 'org-media-preview-overlay)))
    (when (org-media-preview--overlay-live-p
           ov (process-get proc 'org-media-preview-generation))
      (let ((url (overlay-get ov 'org-media-preview-url))
            (link (process-get proc 'org-media-preview-link))
            (command (process-get proc 'org-media-preview-command)))
        (cond
         ((equal label "yt-dlp")
          (unless (org-media-preview--retry-yt-dlp-thumbnail
                   ov url link command)
            (org-media-preview--discard-preview
             ov "%s timed out for %s" label url)))
         ((equal label "ffmpeg")
          (unless (org-media-preview--retry-ffmpeg-thumbnail
                   ov url link command)
            (org-media-preview--put-video-placeholder
             ov url (format "(%s timed out)" label) t)))
         (t
          (org-media-preview--put-video-placeholder
           ov url (format "(%s timed out)" label) t))))))
  (when (process-live-p proc)
    (delete-process proc)))

(defun org-media-preview--attach-process (ov proc buffers label)
  "Attach PROC and BUFFERS to OV with timeout LABEL."
  (let ((timer (run-at-time
                org-media-preview-process-timeout nil
                #'org-media-preview--process-timeout-sentinel proc label)))
    (overlay-put ov 'org-media-preview-process proc)
    (overlay-put ov 'org-media-preview-timer timer)
    (process-put proc 'org-media-preview-overlay ov)
    (process-put proc 'org-media-preview-buffers buffers)
    (process-put proc 'org-media-preview-timer timer)
    (process-put proc 'org-media-preview-generation
                 (overlay-get ov 'org-media-preview-generation))
    (process-put proc 'org-media-preview-work-active t)))

(defun org-media-preview--yt-dlp-handle-success (ov url link buffer)
  "Handle successful yt-dlp output from BUFFER for OV, URL, and LINK."
  (condition-case err
      (with-current-buffer buffer
        (goto-char (point-min))
        (let* ((object (json-parse-buffer
                        :object-type 'alist
                        :array-type 'list
                        :null-object nil
                        :false-object nil))
               (thumbnail-url
                (org-media-preview--thumbnail-url-from-json object)))
          (puthash url object org-media-preview--yt-dlp-cache)
          (if thumbnail-url
              (progn
                (org-media-preview--debug
                 "yt-dlp thumbnail for %s is %s" url thumbnail-url)
                (org-media-preview--start-image-fetch
                 ov thumbnail-url link
                 (and (org-media-preview--yt-dlp-playable-video-p object)
                      url)))
            (org-media-preview--discard-preview
             ov "yt-dlp returned no thumbnail for %s" url))))
    (error
     (org-media-preview--discard-preview
      ov "yt-dlp output handling failed for %s: %s"
      url (error-message-string err)))))

(defun org-media-preview--yt-dlp-sentinel (proc _event)
  "Handle yt-dlp PROC completion."
  (when (memq (process-status proc) '(exit signal))
    (let* ((ov (process-get proc 'org-media-preview-overlay))
           (url (and ov (overlay-get ov 'org-media-preview-url)))
           (link (process-get proc 'org-media-preview-link))
           (buffer (process-buffer proc)))
      (unwind-protect
          (when (and ov
                     (org-media-preview--overlay-live-p
                      ov (process-get proc 'org-media-preview-generation)))
            (if (and (eq (process-status proc) 'exit)
                     (= (process-exit-status proc) 0))
                (org-media-preview--yt-dlp-handle-success ov url link buffer)
              (unless (process-get proc 'org-media-preview-timed-out)
                (process-put proc 'org-media-preview-failed t)
                (org-media-preview--discard-preview
                 ov "yt-dlp failed for %s status=%s exit=%s"
                 url (process-status proc) (process-exit-status proc)))))
        (org-media-preview--cleanup-process proc)))))

(defun org-media-preview--start-yt-dlp-thumbnail (ov url link &optional command)
  "Use yt-dlp to discover a thumbnail for URL and display it in OV."
  (let* ((command (or command
                      (org-media-preview--find-executable
                       org-media-preview-yt-dlp-command)))
         (generation (overlay-get ov 'org-media-preview-generation)))
    (if-let* ((object (gethash url org-media-preview--yt-dlp-cache)))
        (let ((thumbnail-url
               (org-media-preview--thumbnail-url-from-json object)))
          (if thumbnail-url
              (org-media-preview--start-image-fetch
               ov thumbnail-url link
               (and (org-media-preview--yt-dlp-playable-video-p object)
                    url)
               generation)
            (org-media-preview--discard-preview
             ov "yt-dlp returned no thumbnail for %s" url)))
      (org-media-preview--enqueue-work
       'process ov generation
       (lambda ()
         (let ((buffer (generate-new-buffer " *org-media-preview-yt-dlp*")))
           (condition-case err
               (let ((proc
                      (make-process
                       :name "org-media-preview-yt-dlp"
                       :buffer buffer
                       :command (list command
                                      "--dump-single-json"
                                      "--skip-download"
                                      "--no-warnings"
                                      url)
                       :coding 'utf-8
                       :noquery t
                       :sentinel #'org-media-preview--yt-dlp-sentinel)))
                 (org-media-preview--debug
                  "starting yt-dlp %s for %s" command url)
                 (process-put proc 'org-media-preview-link link)
                 (process-put proc 'org-media-preview-command command)
                 (process-put proc 'org-media-preview-generation generation)
                 (org-media-preview--attach-process
                  ov proc (list buffer) "yt-dlp"))
             (error
              (when (buffer-live-p buffer)
                (kill-buffer buffer))
              (org-media-preview--discard-preview
               ov "yt-dlp start failed for %s: %s"
               url (error-message-string err))
              (org-media-preview--finish-work 'process t)))))))))

(defun org-media-preview--ffmpeg-handle-success (ov url link buffer)
  "Handle successful ffmpeg output from BUFFER for OV, URL, and LINK."
  (condition-case err
      (with-current-buffer buffer
        (let ((data (buffer-substring-no-properties (point-min) (point-max))))
          (when (multibyte-string-p data)
            (setq data (encode-coding-string data 'binary)))
          (if (and (> (length data) 8)
                   (string-prefix-p "\211PNG\r\n\032\n" data))
              (org-media-preview--put-image
               ov (org-media-preview--create-video-thumbnail-image
                   data 'png link "image/png")
               url 'video-thumbnail org-media-preview-video-map)
            (org-media-preview--put-video-placeholder ov url "(no thumbnail)" t))))
    (error
     (org-media-preview--put-video-placeholder
      ov url (format "(ffmpeg error: %s)" (error-message-string err)) t))))

(defun org-media-preview--ffmpeg-sentinel (proc _event)
  "Handle ffmpeg PROC completion."
  (when (memq (process-status proc) '(exit signal))
    (let* ((ov (process-get proc 'org-media-preview-overlay))
           (url (and ov (overlay-get ov 'org-media-preview-url)))
           (link (process-get proc 'org-media-preview-link))
           (buffer (process-buffer proc)))
      (unwind-protect
          (when (and ov
                     (org-media-preview--overlay-live-p
                      ov (process-get proc 'org-media-preview-generation)))
            (if (and (eq (process-status proc) 'exit)
                     (= (process-exit-status proc) 0))
                (org-media-preview--ffmpeg-handle-success ov url link buffer)
              (unless (process-get proc 'org-media-preview-timed-out)
                (process-put proc 'org-media-preview-failed t)
                (org-media-preview--put-video-placeholder
                 ov url "(ffmpeg failed)" t))))
        (org-media-preview--cleanup-process proc)))))

(defun org-media-preview--start-ffmpeg-thumbnail (ov url link &optional command)
  "Use ffmpeg to extract a thumbnail for direct video URL into OV."
  (let* ((command (or command
                      (org-media-preview--find-executable
                       org-media-preview-ffmpeg-command)))
         (generation (overlay-get ov 'org-media-preview-generation)))
    (org-media-preview--enqueue-work
     'process ov generation
     (lambda ()
       (let ((buffer (generate-new-buffer " *org-media-preview-ffmpeg*"))
             (stderr-buffer
              (generate-new-buffer " *org-media-preview-ffmpeg-stderr*")))
         (condition-case err
             (let ((proc
                    (make-process
                     :name "org-media-preview-ffmpeg"
                     :buffer buffer
                     :stderr stderr-buffer
                     :command (list command
                                    "-hide_banner"
                                    "-loglevel" "error"
                                    "-ss" (number-to-string
                                           org-media-preview-video-thumbnail-time)
                                    "-i" url
                                    "-frames:v" "1"
                                    "-f" "image2pipe"
                                    "-vcodec" "png"
                                    "-")
                     :coding 'no-conversion
                     :noquery t
                     :sentinel #'org-media-preview--ffmpeg-sentinel)))
               (org-media-preview--debug
                "starting ffmpeg %s for %s" command url)
               (process-put proc 'org-media-preview-link link)
               (process-put proc 'org-media-preview-command command)
               (process-put proc 'org-media-preview-generation generation)
               (org-media-preview--attach-process
                ov proc (list buffer stderr-buffer) "ffmpeg"))
           (error
            (dolist (process-buffer (list buffer stderr-buffer))
              (when (buffer-live-p process-buffer)
                (kill-buffer process-buffer)))
            (org-media-preview--put-video-placeholder
             ov url (format "(ffmpeg start failed: %s)"
                            (error-message-string err))
             t)
            (org-media-preview--finish-work 'process t))))))))

(defun org-media-preview--preview-video (ov url link)
  "Display a temporary video preview in OV for URL and LINK."
  (org-media-preview--register-overlay ov url 'video)
  (org-media-preview--put-loading ov "[loading video preview...]")
  (let ((yt-dlp (org-media-preview--find-executable
                 org-media-preview-yt-dlp-command))
        (ffmpeg (org-media-preview--find-executable
                 org-media-preview-ffmpeg-command)))
    (org-media-preview--debug
     "preview video %s yt-dlp=%s ffmpeg=%s"
     url (or yt-dlp "missing") (or ffmpeg "missing"))
    (cond
     ((not org-media-preview-enable-video-thumbnails)
      (if (org-media-preview-direct-video-url-p url)
          (org-media-preview--put-video-placeholder ov url)
        (org-media-preview--discard-preview
         ov "video thumbnails disabled for unconfirmed video page %s" url))
      t)
     ((and (org-media-preview-direct-video-url-p url) ffmpeg)
      (org-media-preview--start-ffmpeg-thumbnail ov url link ffmpeg))
     ((org-media-preview-direct-video-url-p url)
      (org-media-preview--put-video-placeholder
       ov url
       (unless ffmpeg
         "(install ffmpeg for thumbnails)")
       (not ffmpeg))
      t)
     ((and (org-media-preview-video-page-url-p url) yt-dlp)
      (org-media-preview--start-yt-dlp-thumbnail ov url link yt-dlp))
     ((org-media-preview-video-page-url-p url)
      (org-media-preview--discard-preview
       ov "yt-dlp missing for unconfirmed video page %s" url)
      t)
     (t
      (org-media-preview--discard-preview
       ov "not enough evidence to preview video %s" url)
      t))))

(defun org-media-preview--preview-url (ov url link &optional probe)
  "Preview URL in OV.
LINK is the Org link element.  When PROBE is non-nil, issue a HEAD request for
URLs that are not recognized by extension or host."
  (unless (overlay-get ov 'org-media-preview-generation)
    (overlay-put ov 'org-media-preview-generation
                 (org-media-preview--next-generation)))
  (cond
   ((org-media-preview-image-url-p url)
    (org-media-preview--start-image-fetch ov url link))
   ((org-media-preview-video-url-p url)
    (org-media-preview--preview-video ov url link))
   ((or probe org-media-preview-probe-unknown-links)
    (org-media-preview--probe-url ov url link))
   (t nil)))

(defun org-media-preview--org-link-preview (ov path link)
  "Org `:preview' handler for HTTP(S) links.
OV, PATH, and LINK follow Org's link preview handler convention."
  (when-let* ((url (org-media-preview--link-url link path)))
    (org-media-preview--preview-url ov url link)))

(defun org-media-preview--org-link-preview-around (original &rest args)
  "Preview fallback URL targets around ORIGINAL `org-link-preview'."
  (if-let* ((target (and (derived-mode-p 'org-mode)
                         (not (org-media-preview--link-at-point))
                         (org-media-preview--target-at-point))))
      (or (org-media-preview--preview-target target t)
          (apply original args))
    (apply original args)))

(defun org-media-preview--make-overlay (link)
  "Create and return a preview overlay for Org LINK."
  (pcase-let ((`(,beg . ,end) (org-media-preview--link-bounds link)))
    (org-media-preview--clear-range beg end)
    (make-overlay beg end nil nil nil)))

(defun org-media-preview--make-overlay-at (beg end)
  "Create and return a preview overlay from BEG to END."
  (org-media-preview--clear-range beg end)
  (make-overlay beg end nil nil nil))

(defun org-media-preview--http-url-p (url)
  "Return non-nil when URL is an HTTP(S) URL string."
  (and url (string-match-p "\\`https?://" url)))

(defun org-media-preview--current-line-url-target ()
  "Return a preview target for an HTTP(S) URL on the current line."
  (save-excursion
    (let ((end (line-end-position))
          (url nil)
          (beg nil)
          (url-end nil))
      (goto-char (line-beginning-position))
      (when (re-search-forward org-media-preview--url-regexp end t)
        (setq beg (match-beginning 0)
              url-end (match-end 0)
              url (org-media-preview--trim-url
                   (buffer-substring-no-properties beg url-end)))
        (setq url-end (+ beg (length url)))
        (when (org-media-preview--http-url-p url)
          (list :url url :beg beg :end url-end :link nil))))))

(defun org-media-preview--trim-url (url)
  "Return URL without trailing punctuation commonly adjacent to prose."
  (replace-regexp-in-string
   "&amp;" "&"
   (string-trim-right url "[]).,;:!?\"'”’、。]+")
   t t))

(defun org-media-preview--previewable-target-p (target probe)
  "Return non-nil when TARGET should be attempted with PROBE."
  (let ((url (plist-get target :url)))
    (or (org-media-preview-image-url-p url)
        (org-media-preview-video-url-p url)
        probe
        org-media-preview-probe-unknown-links)))

(defun org-media-preview--target-sort< (left right)
  "Return non-nil when LEFT should be previewed before RIGHT."
  (let ((left-beg (plist-get left :beg))
        (right-beg (plist-get right :beg))
        (left-end (plist-get left :end))
        (right-end (plist-get right :end)))
    (or (> left-beg right-beg)
        (and (= left-beg right-beg)
             (> left-end right-end)))))

(defun org-media-preview--position-in-ranges-p (position ranges)
  "Return non-nil when POSITION is inside one of RANGES."
  (cl-some (lambda (range)
             (and (<= (car range) position)
                  (< position (cdr range))))
           ranges))

(defun org-media-preview--property-drawer-ranges ()
  "Return property drawer ranges in the current Org buffer."
  (let (ranges)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward "^[ \t]*:PROPERTIES:[ \t]*$" nil t)
        (let ((beg (line-beginning-position)))
          (when (re-search-forward "^[ \t]*:END:[ \t]*$" nil t)
            (push (cons beg (line-end-position)) ranges)))))
    ranges))

(defun org-media-preview--collect-org-link-targets (ast)
  "Collect HTTP(S) Org link targets from AST."
  (let (targets ranges)
    (org-element-map ast 'link
      (lambda (link)
        (when (org-media-preview--http-link-p link)
          (pcase-let ((`(,beg . ,end) (org-media-preview--link-bounds link)))
            (push (cons beg end) ranges)
            (when-let* ((url (org-media-preview--link-url link)))
              (push (list :url url :beg beg :end end :link link)
                    targets))))))
    (cons targets ranges)))

(defun org-media-preview--collect-entry-url-targets (ast)
  "Collect Org entry URL property preview targets from AST."
  (let (targets)
    (org-element-map ast 'headline
      (lambda (headline)
        (goto-char (org-element-property :begin headline))
        (when-let* ((target (and (not (org-media-preview--entry-body-url-p))
                                 (org-media-preview--entry-url-property-target))))
          (push target targets))))
    targets))

(defun org-media-preview--collect-plain-url-targets (skip-ranges)
  "Collect plain HTTP(S) URL targets outside SKIP-RANGES."
  (let (targets)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward org-media-preview--url-regexp nil t)
        (let* ((beg (match-beginning 0))
               (raw-end (match-end 0))
               (url (org-media-preview--trim-url
                     (buffer-substring-no-properties beg raw-end)))
               (end (+ beg (length url))))
          (when (and (org-media-preview--http-url-p url)
                     (not (org-media-preview--position-in-ranges-p
                           beg skip-ranges)))
            (push (list :url url :beg beg :end end :link nil)
                  targets)))))
    targets))

(defun org-media-preview--dedupe-targets (targets)
  "Return TARGETS without duplicate URL and range entries."
  (let ((seen (make-hash-table :test #'equal))
        result)
    (dolist (target targets)
      (let ((key (list (plist-get target :url)
                       (plist-get target :beg)
                       (plist-get target :end))))
        (unless (gethash key seen)
          (puthash key t seen)
          (push target result))))
    (nreverse result)))

(defun org-media-preview--collect-buffer-targets (&optional probe)
  "Collect preview targets from the current Org buffer.
When PROBE is non-nil, keep unknown HTTP(S) URLs for later media probing."
  (let* ((ast (org-element-parse-buffer))
         (link-data (org-media-preview--collect-org-link-targets ast))
         (link-targets (car link-data))
         (link-ranges (cdr link-data))
         (property-ranges (org-media-preview--property-drawer-ranges))
         (skip-ranges (append link-ranges property-ranges))
         (targets (append link-targets
                          (org-media-preview--collect-entry-url-targets ast)
                          (org-media-preview--collect-plain-url-targets
                           skip-ranges))))
    (cl-remove-if-not
     (lambda (target)
       (org-media-preview--previewable-target-p target probe))
     (org-media-preview--dedupe-targets targets))))

(defun org-media-preview--entry-property-drawer-end ()
  "Return bounds for current Org entry's property drawer end line."
  (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (org-end-of-subtree t t))))
      (when (re-search-forward "^[ \t]*:PROPERTIES:[ \t]*$" end t)
        (when (re-search-forward "^[ \t]*:END:[ \t]*$" end t)
          (cons (line-beginning-position) (line-end-position)))))))

(defun org-media-preview--entry-body-url-p ()
  "Return non-nil when current Org entry body contains an HTTP(S) URL."
  (when (derived-mode-p 'org-mode)
    (save-excursion
      (org-back-to-heading t)
      (let* ((subtree-end (save-excursion (org-end-of-subtree t t)))
             (drawer-end (cdr (org-media-preview--entry-property-drawer-end)))
             (body-start (or (and drawer-end (1+ drawer-end))
                             (progn
                               (forward-line 1)
                               (point)))))
        (goto-char body-start)
        (re-search-forward org-media-preview--url-regexp subtree-end t)))))

(defun org-media-preview--entry-url-property-target ()
  "Return a preview target for the current Org entry's URL property."
  (when-let* ((url (and (derived-mode-p 'org-mode)
                       (org-entry-get (point) "URL"))))
    (setq url (string-trim url))
    (when (org-media-preview--http-url-p url)
      (pcase-let ((`(,beg . ,end)
                   (or (org-media-preview--entry-property-drawer-end)
                       (save-excursion
                         (org-back-to-heading t)
                         (cons (line-beginning-position) (line-end-position))))))
        (list :url url :beg beg :end end :link nil)))))

(defun org-media-preview--target-at-point ()
  "Return the best media preview target at point."
  (if-let* ((link (org-media-preview--link-at-point))
            (url (org-media-preview--link-url link)))
      (pcase-let ((`(,beg . ,end) (org-media-preview--link-bounds link)))
        (list :url url :beg beg :end end :link link))
    (or (org-media-preview--current-line-url-target)
        (org-media-preview--entry-url-property-target))))

(defun org-media-preview--preview-target (target &optional probe)
  "Preview media TARGET.
When PROBE is non-nil, issue a HEAD request for unrecognized URLs."
  (let* ((url (plist-get target :url))
         (link (plist-get target :link))
         (beg-marker (copy-marker (plist-get target :beg) nil))
         (end-marker (copy-marker (plist-get target :end) t))
         (ov (org-media-preview--make-overlay-at
              (marker-position beg-marker)
              (marker-position end-marker))))
    (overlay-put ov 'org-media-preview-generation
                 (org-media-preview--next-generation))
    (unwind-protect
        (if (org-media-preview--preview-url ov url link probe)
            t
          (delete-overlay ov)
          nil)
      (set-marker beg-marker nil)
      (set-marker end-marker nil))))

(defun org-media-preview--target-has-preview-p (target)
  "Return non-nil when TARGET already has a live preview overlay."
  (let ((beg (plist-get target :beg))
        (end (plist-get target :end))
        (buffer (current-buffer)))
    (cl-some
     (lambda (ov)
       (and (eq (overlay-buffer ov) buffer)
            (org-media-preview--overlay-overlaps-range-p ov beg end)))
     org-media-preview--overlays)))

;;;###autoload
(defun org-media-preview-at-point (&optional no-probe)
  "Preview the HTTP(S) media link at point.
When point is not on a link, fall back to an HTTP(S) URL on the current line or
the current Org entry's URL property.  By default, probe links that do not have
known media extensions.  With prefix NO-PROBE, only preview URLs recognized by
extension or known host."
  (interactive "P")
  (unless (derived-mode-p 'org-mode)
    (user-error "Not in an Org buffer"))
  (let* ((target (or (org-media-preview--target-at-point)
                     (user-error "No HTTP(S) URL at point or current entry"))))
    (unless (org-media-preview--preview-target target (not no-probe))
      (user-error "No media preview available for %s"
                  (plist-get target :url)))))

;;;###autoload
(defun org-media-preview-buffer (&optional refresh)
  "Preview recognized HTTP(S) media links in the current Org buffer.
Without prefix, only add missing previews.  With prefix REFRESH, clear existing
previews first and issue HEAD requests for links that do not have known media
extensions or video hosts."
  (interactive "P")
  (unless (derived-mode-p 'org-mode)
    (user-error "Not in an Org buffer"))
  (when refresh
    (org-media-preview-clear (point-min) (point-max)))
  (let* ((probe refresh)
         (targets (save-excursion
                    (org-media-preview--collect-buffer-targets probe)))
         (targets (if refresh
                      targets
                    (cl-remove-if
                     #'org-media-preview--target-has-preview-p targets))))
    (org-media-preview--progress-start (length targets))
    (dolist (target (sort targets #'org-media-preview--target-sort<))
      (unless (org-media-preview--preview-target target probe)
        (org-media-preview--progress-finish t)))))

(defun org-media-preview--url-at-point ()
  "Return preview or Org HTTP(S) URL at point."
  (or (get-char-property (point) 'org-media-preview-url)
      (when-let* ((link (org-media-preview--link-at-point)))
        (org-media-preview--link-url link))))

(defun org-media-preview--status-for-url (url)
  "Return most recent status for URL, or nil."
  (or (gethash url org-media-preview--status-cache)
      (cl-loop for ov in org-media-preview--overlays
               when (and (overlay-buffer ov)
                         (equal (overlay-get ov 'org-media-preview-url) url))
               return (list
                       :status (overlay-get ov 'org-media-preview-status)
                       :message (overlay-get
                                 ov 'org-media-preview-status-message)))))

(defun org-media-preview--url-at-mouse-event (event)
  "Return preview URL from mouse EVENT, or nil."
  (when-let* ((string-position (posn-string (event-start event))))
    (pcase-let ((`(,string . ,position) string-position))
      (get-text-property position 'org-media-preview-url string))))

;;;###autoload
(defun org-media-preview-diagnose ()
  "Report local capabilities used by `org-media-preview'."
  (interactive)
  (message
   (concat
    "org-media-preview diagnose: graphic=%s image-types=%S "
    "yt-dlp=%s ffmpeg=%s player=%s")
   (display-graphic-p)
   (delq nil
         (mapcar (lambda (type)
                   (and (image-type-available-p type) type))
                 '(jpeg png gif svg webp)))
   (or (org-media-preview--find-executable org-media-preview-yt-dlp-command)
       "missing")
   (or (org-media-preview--find-executable org-media-preview-ffmpeg-command)
       "missing")
   (or (org-media-preview--find-executable
        (car (split-string-and-unquote org-media-preview-video-player)))
       "missing")))

;;;###autoload
(defun org-media-preview-diagnose-at-point ()
  "Report the most recent preview status for the URL at point."
  (interactive)
  (if-let* ((url (org-media-preview--url-at-point)))
      (let* ((status (org-media-preview--status-for-url url))
             (status-name (or (plist-get status :status) 'unknown))
             (message (or (plist-get status :message) "no status recorded")))
        (message "org-media-preview: %s: %s (%s)"
                 status-name message url))
    (user-error "No media URL at point")))

;;;###autoload
(defun org-media-preview-play-url (url)
  "Play URL using `org-media-preview-video-player'."
  (interactive "sVideo URL: ")
  (let* ((player-command (split-string-and-unquote org-media-preview-video-player))
         (player (org-media-preview--find-executable (car player-command))))
    (unless player
      (user-error "Cannot find video player: %s" (car player-command)))
    (let ((command (append (cons player (cdr player-command))
                           org-media-preview-video-player-args
                           (list url))))
    (org-media-preview--debug "starting player command %S" command)
    (make-process
     :name "org-media-preview-player"
     :command command
     :noquery t))))

;;;###autoload
(defun org-media-preview-play-at-point ()
  "Play the media URL at point using `org-media-preview-video-player'."
  (interactive)
  (if-let* ((url (org-media-preview--url-at-point)))
      (org-media-preview-play-url url)
    (user-error "No media URL at point")))

;;;###autoload
(defun org-media-preview-play-at-mouse (event)
  "Play the preview URL clicked in mouse EVENT."
  (interactive "e")
  (if-let* ((url (org-media-preview--url-at-mouse-event event)))
      (org-media-preview-play-url url)
    (mouse-set-point event)
    (org-media-preview-play-at-point)))

(defun org-media-preview--enable-link-preview ()
  "Register Org link preview handlers for HTTP(S) links."
  (unless org-media-preview--previous-previews
    (setq org-media-preview--previous-previews
          (mapcar (lambda (type)
                    (cons type (org-link-get-parameter type :preview)))
                  '("http" "https"))))
  (org-link-set-parameters "http" :preview #'org-media-preview--org-link-preview)
  (org-link-set-parameters "https" :preview #'org-media-preview--org-link-preview)
  (when (fboundp 'org-link-preview)
    (advice-add 'org-link-preview
                :around #'org-media-preview--org-link-preview-around)))

(defun org-media-preview--disable-link-preview ()
  "Restore Org link preview handlers replaced by this package."
  (dolist (entry org-media-preview--previous-previews)
    (org-link-set-parameters (car entry) :preview (cdr entry)))
  (when (fboundp 'org-link-preview)
    (advice-remove 'org-link-preview
                   #'org-media-preview--org-link-preview-around))
  (setq org-media-preview--previous-previews nil))

;;;###autoload
(define-minor-mode org-media-preview-mode
  "Toggle temporary previews for remote Org media links.
This is a global minor mode because Org link preview handlers are registered
globally."
  :global t
  :group 'org-media-preview
  (if org-media-preview-mode
      (org-media-preview--enable-link-preview)
    (org-media-preview--disable-link-preview)
    (org-media-preview-clear)))

(provide 'org-media-preview)
;;; org-media-preview.el ends here
