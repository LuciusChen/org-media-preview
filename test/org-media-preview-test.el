;;; org-media-preview-test.el --- Tests for org-media-preview -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'ert)
(require 'org)
(require 'org-media-preview)

(ert-deftest org-media-preview-url-classification ()
  (should (org-media-preview-image-url-p "https://example.com/a.jpg"))
  (should (org-media-preview-image-url-p "https://example.com/a.PNG?x=1"))
  (should-not (org-media-preview-image-url-p "https://example.com/a.txt"))
  (should (org-media-preview-direct-video-url-p "https://example.com/v.mp4"))
  (should (org-media-preview-direct-video-url-p "https://example.com/live.m3u8?token=1"))
  (should (org-media-preview-video-page-url-p "https://www.youtube.com/watch?v=abc"))
  (should (org-media-preview-video-page-url-p "https://twitter.com/u/status/1/video/1"))
  (should (org-media-preview-video-page-url-p "https://x.com/u/status/1/video/1"))
  (should (org-media-preview-video-page-url-p "https://t.co/hfgVt368bB"))
  (should (org-media-preview-video-url-p "https://youtu.be/abc")))

(ert-deftest org-media-preview-link-url ()
  (with-temp-buffer
    (org-mode)
    (insert "[[https://example.com/path/image.jpg?x=1]]")
    (goto-char (point-min))
    (search-forward "example")
    (let ((link (org-element-context)))
      (should (equal (org-media-preview--link-url link)
                     "https://example.com/path/image.jpg?x=1")))))

(ert-deftest org-media-preview-org-image-width-uses-attr-org ()
  (with-temp-buffer
    (org-mode)
    (insert "#+ATTR_ORG: :width 320\n[[https://example.com/image.jpg]]")
    (goto-char (point-min))
    (search-forward "https")
    (should (= (org-media-preview--org-image-width (org-element-context))
               320))))

(ert-deftest org-media-preview-org-image-width-ignores-unsupported-values ()
  (with-temp-buffer
    (org-mode)
    (insert "#+ATTR_ORG: :width 50%\n[[https://example.com/image.jpg]]")
    (goto-char (point-min))
    (search-forward "https")
    (should-not (org-media-preview--org-image-width (org-element-context)))))

(ert-deftest org-media-preview-create-image-applies-max-dimensions ()
  (let (called)
    (cl-letf (((symbol-function 'create-image)
               (lambda (&rest args)
                 (setq called args)
                 'fake-image))
              ((symbol-function 'org-media-preview--org-image-width)
               (lambda (_link) nil)))
      (let ((org-media-preview-max-width 640)
            (org-media-preview-max-height 360))
        (should (eq (org-media-preview--create-image "data" nil nil)
                    'fake-image))
        (should (equal called
                       '("data" nil t :max-width 640 :max-height 360)))))))

(ert-deftest org-media-preview-image-type-from-content-type ()
  (should (eq (org-media-preview--image-type-from-content-type "image/jpeg")
              'jpeg))
  (should (eq (org-media-preview--image-type-from-content-type " image/webp ")
              'webp))
  (should-not (org-media-preview--image-type-from-content-type "text/html")))

(ert-deftest org-media-preview-create-video-thumbnail-falls-back-to-original-cover ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--create-image)
               (lambda (data type link)
                 (setq called (list data type link))
                 'image))
              ((symbol-function 'image-type-available-p)
               (lambda (_type) nil)))
        (should (eq (org-media-preview--create-video-thumbnail-image
                   "jpegdata" 'jpeg 'link "image/jpeg")
                  'image))
      (should (equal called '("jpegdata" jpeg link))))))

(ert-deftest org-media-preview-create-video-thumbnail-adds-play-overlay ()
  (let (created-svg)
    (cl-letf (((symbol-function 'org-media-preview--create-image)
               (lambda (_data _type _link)
                 '(image :type jpeg :data "jpegdata")))
              ((symbol-function 'image-type-available-p)
               (lambda (type)
                 (eq type 'svg)))
              ((symbol-function 'display-graphic-p)
               (lambda (&optional _display) t))
              ((symbol-function 'image-size)
               (lambda (_image &optional _pixels _frame)
                 '(400 . 300)))
              ((symbol-function 'org-media-preview--safe-create-image)
               (lambda (data type data-p &rest _props)
                 (setq created-svg data)
                 (list 'image :type type :data data :data-p data-p)))
              ((symbol-function 'org-media-preview--image-displayable-p)
               (lambda (_image) t)))
      (let ((image (org-media-preview--create-video-thumbnail-image
                    "jpegdata" 'jpeg 'link "image/jpeg")))
        (should (eq (plist-get (cdr image) :type) 'svg))
        (should (string-match-p "<circle" created-svg))
        (should (string-match-p "<polygon" created-svg))
        (should (string-match-p "data:image/jpeg;base64," created-svg))))))

(ert-deftest org-media-preview-create-image-falls-back-to-auto-type ()
  (let (calls)
    (cl-letf (((symbol-function 'create-image)
               (lambda (&rest args)
                 (push args calls)
                 (and (not (nth 1 args)) 'fake-image)))
              ((symbol-function 'org-media-preview--org-image-width)
               (lambda (_link) nil)))
      (should (eq (org-media-preview--create-image "data" 'jpeg nil)
                  'fake-image))
      (should (equal (nreverse calls)
                     '(("data" jpeg t :max-width 400 :max-height 400)
                       ("data" nil t :max-width 400 :max-height 400)))))))

(ert-deftest org-media-preview-text-inserts-keyboard-reachable-line ()
  (with-temp-buffer
    (insert "[[https://example.com/image.jpg]]")
    (set-buffer-modified-p nil)
    (let ((ov (make-overlay (point-min) (point-max))))
      (org-media-preview--put-text
       ov "[loading image...]" 'org-media-preview-placeholder
       nil "https://example.com/image.jpg" 'image)
      (should-not (overlay-get ov 'display))
      (should-not (overlay-get ov 'after-string))
      (should (equal (buffer-string)
                     "[[https://example.com/image.jpg]]\n[loading image...]\n"))
      (goto-char (point-min))
      (search-forward "[loading")
      (should (equal (get-char-property (point) 'org-media-preview-url)
                     "https://example.com/image.jpg"))
      (should-not (buffer-modified-p)))))

(ert-deftest org-media-preview-clear-removes-inserted-preview-line ()
  (with-temp-buffer
    (insert "[[https://example.com/image.jpg]]\nnext")
    (goto-char (point-min))
    (let ((ov (make-overlay (point-min) (line-end-position))))
      (org-media-preview--register-overlay ov "https://example.com/image.jpg" 'image)
      (org-media-preview--put-text
       ov "[loading image...]" 'org-media-preview-placeholder
       nil "https://example.com/image.jpg" 'image)
      (should (equal (buffer-string)
                     "[[https://example.com/image.jpg]]\n[loading image...]\nnext"))
      (org-media-preview--delete-overlay ov)
      (should (equal (buffer-string)
                     "[[https://example.com/image.jpg]]\nnext")))))

(ert-deftest org-media-preview-before-save-clears-preview-lines ()
  (with-temp-buffer
    (insert "[[https://example.com/image.jpg]]\nnext")
    (goto-char (point-min))
    (let ((ov (make-overlay (point-min) (line-end-position))))
      (org-media-preview--register-overlay ov "https://example.com/image.jpg" 'image)
      (org-media-preview--put-text
       ov "[loading image...]" 'org-media-preview-placeholder
       nil "https://example.com/image.jpg" 'image)
      (org-media-preview--before-save)
      (should (equal (buffer-string)
                     "[[https://example.com/image.jpg]]\nnext")))))

(ert-deftest org-media-preview-video-thumbnail-inserts-only-image-line ()
  (cl-letf (((symbol-function 'image-flush) #'ignore))
    (with-temp-buffer
      (insert "[[https://example.com/video.mp4]]")
      (let ((ov (make-overlay (point-min) (point-max)))
            (image '(image :type png :data "fake")))
        (org-media-preview--put-image
         ov image "https://example.com/video.mp4"
         'video-thumbnail org-media-preview-video-map)
        (goto-char (point-min))
        (forward-line 1)
        (should (equal (buffer-substring-no-properties
                        (line-beginning-position) (line-end-position))
                       (string #xa0)))
        (should (equal (get-char-property (point) 'display) image))
        (let ((display-overlay
               (overlay-get ov 'org-media-preview-display-overlay)))
          (should (overlayp display-overlay))
          (should (equal (overlay-get display-overlay 'display) image)))
        (should-not (string-match-p
                     "\\[play\\]"
                     (buffer-substring-no-properties (point-min) (point-max))))
        (should (equal (get-char-property (point) 'org-media-preview-url)
                       "https://example.com/video.mp4"))))))

(ert-deftest org-media-preview-put-image-nil-does-not-expose-anchor ()
  (with-temp-buffer
    (insert "[[https://example.org/image.png]]")
    (let ((ov (make-overlay (point-min) (point-max))))
      (org-media-preview--put-image
       ov nil "https://example.org/image.png" 'image nil)
      (should (string-match-p
               "\\[image unavailable: cannot create image\\]"
               (buffer-string)))
      (should-not (string-match-p "^x$" (buffer-string))))))

(ert-deftest org-media-preview-put-image-undisplayable-shows-fallback ()
  (cl-letf (((symbol-function 'display-graphic-p)
             (lambda (&optional _display) t))
            ((symbol-function 'image-size)
             (lambda (&rest _args)
               (error "bad image"))))
    (with-temp-buffer
      (insert "[[https://example.org/image.png]]")
      (let ((ov (make-overlay (point-min) (point-max))))
        (org-media-preview--put-image
         ov '(image :type jpeg :data "bad")
         "https://example.org/image.png" 'image nil)
        (should (string-match-p
                 "\\[image unavailable: cannot create image\\]"
                 (buffer-string)))))))

(ert-deftest org-media-preview-put-image-restores-point-outside-preview ()
  (let ((buffer (generate-new-buffer " *omp-point*")))
    (unwind-protect
        (cl-letf (((symbol-function 'image-flush) #'ignore))
          (switch-to-buffer buffer)
          (insert "[[https://example.com/video.mp4]]")
          (let ((ov (make-overlay (point-min) (point-max)))
                (image '(image :type png :data "fake")))
            (org-media-preview--put-loading ov "[loading video thumbnail...]")
            (goto-char (point-min))
            (forward-line 1)
            (should (string-match-p
                     "\\[loading video thumbnail\\.\\.\\.\\]"
                     (thing-at-point 'line t)))
            (org-media-preview--put-image
             ov image "https://example.com/video.mp4"
             'video-thumbnail org-media-preview-video-map)
            (should (= (window-point (selected-window)) (overlay-start ov)))))
      (when (buffer-live-p buffer)
        (kill-buffer buffer)))))

(ert-deftest org-media-preview-image-survives-org-indent-fontification ()
  (cl-letf (((symbol-function 'image-flush) #'ignore))
    (with-temp-buffer
      (org-mode)
      (org-indent-mode 1)
      (insert "* Heading\n[[https://example.com/video.mp4]]")
      (goto-char (point-min))
      (forward-line 1)
      (let ((ov (make-overlay (line-beginning-position) (line-end-position)))
            (image '(image :type png :data "fake")))
        (org-media-preview--put-image
         ov image "https://example.com/video.mp4"
         'video-thumbnail org-media-preview-video-map)
        (font-lock-ensure)
        (goto-char (point-min))
        (forward-line 2)
        (should (equal (get-char-property (point) 'display) image))))))

(ert-deftest org-media-preview-image-callback-composes-playable-thumbnail ()
  (let ((org-buffer (generate-new-buffer " *omp-org*"))
        called put-args ov)
    (unwind-protect
        (progn
          (with-current-buffer org-buffer
            (insert "video")
            (setq ov (make-overlay (point-min) (point-max))))
          (cl-letf (((symbol-function 'display-graphic-p)
                     (lambda (&optional _display) t))
                    ((symbol-function 'org-media-preview--create-video-thumbnail-image)
                     (lambda (data type link content-type)
                       (setq called (list data type link content-type))
                       'video-image))
                    ((symbol-function 'org-media-preview--put-image)
                     (lambda (_ov image url kind keymap)
                       (setq put-args (list image url kind keymap)))))
          (with-temp-buffer
            (insert "HTTP/1.1 200 OK\nContent-Type: image/jpeg\n\njpegdata")
            (org-media-preview--image-callback
             nil ov "https://video.example/watch/1" 'link 'playable)))
          (should (equal called
                         '("jpegdata" jpeg link "image/jpeg")))
          (should (equal put-args
                         (list 'video-image
                               "https://video.example/watch/1"
                               'video-thumbnail
                               org-media-preview-video-map))))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-image-timeout-retries-once ()
  (let ((org-buffer (generate-new-buffer " *omp-org*"))
        (org-media-preview-retry-count 1)
        (org-media-preview-retry-delay 0)
        called retry-args retry-function ov)
    (unwind-protect
        (progn
          (with-current-buffer org-buffer
            (insert "image")
            (setq ov (make-overlay (point-min) (point-max))))
          (cl-letf (((symbol-function 'org-media-preview--start-image-fetch)
                     (lambda (_ov url link playable)
                       (setq called (list url link playable))
                       t))
                    ((symbol-function 'run-at-time)
                     (lambda (_time _repeat function &rest args)
                       (setq retry-function function
                             retry-args args)
                       'fake-timer))
                    ((symbol-function 'timerp)
                     (lambda (timer)
                       (eq timer 'fake-timer))))
            (with-temp-buffer
              (org-media-preview--image-callback
               (list :error '(timeout . "URL retrieval timed out"))
               ov "https://example.com/a.jpg" 'link nil))
            (should retry-function)
            (apply retry-function retry-args)
            (should (equal called
                           '("https://example.com/a.jpg" link nil)))
            (should (overlay-buffer ov))))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-image-cache-renders-without-request ()
  (let ((org-media-preview--image-cache (make-hash-table :test #'equal))
        called requested)
    (puthash "https://example.com/a.jpg"
             '(:status ok :data "jpegdata" :content-type "image/jpeg" :type jpeg)
             org-media-preview--image-cache)
    (cl-letf (((symbol-function 'org-media-preview--url-retrieve)
               (lambda (&rest _args)
                 (setq requested t)
                 'fake-buffer))
              ((symbol-function 'org-media-preview--render-image-result)
               (lambda (_ov generation fetch-url display-url _link _playable result)
                 (setq called (list generation fetch-url display-url result)))))
      (with-temp-buffer
        (insert "[[https://example.com/a.jpg]]")
        (let ((ov (make-overlay (point-min) (point-max))))
          (overlay-put ov 'org-media-preview-generation 7)
          (should (org-media-preview--start-image-fetch
                   ov "https://example.com/a.jpg" nil))
          (should-not requested)
          (should (equal called
                         '(7
                           "https://example.com/a.jpg"
                           "https://example.com/a.jpg"
                           (:status ok
                            :data "jpegdata"
                            :content-type "image/jpeg"
                            :type jpeg)))))))))

(ert-deftest org-media-preview-request-queue-respects-limit ()
  (let ((org-media-preview-max-concurrent-requests 1)
        (org-media-preview--request-queue nil)
        (org-media-preview--active-requests 0)
        (org-media-preview--image-cache (make-hash-table :test #'equal))
        (org-media-preview--image-inflight (make-hash-table :test #'equal))
        calls)
    (cl-letf (((symbol-function 'org-media-preview--url-retrieve)
               (lambda (url _callback _args)
                 (push url calls)
                 'fake-buffer)))
      (with-temp-buffer
        (insert "a\nb")
        (let ((ov-a (make-overlay (point-min) (point-min)))
              (ov-b (make-overlay (point-max) (point-max))))
          (overlay-put ov-a 'org-media-preview-generation 1)
          (overlay-put ov-b 'org-media-preview-generation 2)
          (org-media-preview--start-image-fetch
           ov-a "https://example.com/a.jpg" nil)
          (org-media-preview--start-image-fetch
           ov-b "https://example.com/b.jpg" nil)
          (should (equal (reverse calls)
                         '("https://example.com/a.jpg")))
          (should (= org-media-preview--active-requests 1))
          (should (= (length org-media-preview--request-queue) 1))
          (org-media-preview--finish-work 'request)
          (should (equal (reverse calls)
                         '("https://example.com/a.jpg"
                           "https://example.com/b.jpg"))))))))

(ert-deftest org-media-preview-progress-is-target-based ()
  (let ((org-media-preview-show-progress nil)
        (org-media-preview--progress nil)
        (org-media-preview--request-queue nil)
        (org-media-preview--active-requests 1)
        (org-media-preview--active-processes 1))
    (with-temp-buffer
      (insert "image")
      (let ((ov (make-overlay (point-min) (point-max))))
        (org-media-preview--progress-start 1)
        (org-media-preview--finish-work 'request t)
        (should (= (plist-get org-media-preview--progress :done) 0))
        (org-media-preview--finish-target ov t)
        (should (= (plist-get org-media-preview--progress :done) 1))
        (should (= (plist-get org-media-preview--progress :failed) 1))
        (setq org-media-preview--active-processes 0)
        (org-media-preview--progress-message)
        (should-not org-media-preview--progress)))))

(ert-deftest org-media-preview-progress-finishes-cache-hit ()
  (let ((org-media-preview-show-progress nil)
        (org-media-preview--progress nil)
        (org-media-preview--active-requests 0)
        (org-media-preview--active-processes 0)
        (org-media-preview--image-cache (make-hash-table :test #'equal)))
    (puthash "https://example.com/a.jpg"
             '(:status ok :data "jpegdata" :content-type "image/jpeg" :type jpeg)
             org-media-preview--image-cache)
    (cl-letf (((symbol-function 'org-media-preview--create-image)
               (lambda (&rest _args) 'fake-image))
              ((symbol-function 'org-media-preview--image-displayable-p)
               (lambda (_image) t))
              ((symbol-function 'image-flush)
               (lambda (&rest _args) nil))
              ((symbol-function 'org-media-preview--install-image-overlay)
               (lambda (&rest _args) t)))
      (with-temp-buffer
        (insert "[[https://example.com/a.jpg]]")
        (let ((ov (make-overlay (point-min) (point-max))))
          (overlay-put ov 'org-media-preview-generation 1)
          (org-media-preview--progress-start 1)
          (should (org-media-preview--start-image-fetch
                   ov "https://example.com/a.jpg" nil))
          (should-not org-media-preview--progress))))))

(ert-deftest org-media-preview-stale-image-result-does-not-render ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--put-image)
               (lambda (&rest _args)
                 (setq called t))))
      (with-temp-buffer
        (insert "image")
        (let ((ov (make-overlay (point-min) (point-max))))
          (overlay-put ov 'org-media-preview-generation 2)
          (org-media-preview--render-image-result
           ov 1 "https://example.com/a.jpg" "https://example.com/a.jpg"
           nil nil '(:status ok :data "data" :content-type "image/png" :type png))
          (should-not called))))))

(ert-deftest org-media-preview-retry-error-shows-placeholder ()
  (let ((org-buffer (generate-new-buffer " *omp-org*"))
        (org-media-preview-retry-count 1)
        retry-args retry-function)
    (unwind-protect
        (let (ov)
          (with-current-buffer org-buffer
            (insert "image")
            (setq ov (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay
             ov "https://example.com/a.jpg" 'image)
            (org-media-preview--put-loading ov "[loading image...]"))
          (cl-letf (((symbol-function 'run-at-time)
                     (lambda (_time _repeat function &rest args)
                       (setq retry-function function
                             retry-args args)
                       'fake-timer))
                    ((symbol-function 'timerp)
                     (lambda (timer)
                       (eq timer 'fake-timer))))
            (should
             (org-media-preview--schedule-retry
              ov 'image "image request"
              (lambda ()
                (error "retry failed"))))
            (should retry-function)
            (apply retry-function retry-args)
            (with-current-buffer org-buffer
              (should (string-match-p
                       "\\[preview retry error: retry failed\\]"
                       (buffer-string))))))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-preview-url-dispatches-image ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--start-image-fetch)
               (lambda (_ov url _link &optional playable)
                 (setq called (list url playable))
                 t)))
      (with-temp-buffer
        (org-mode)
        (insert "[[https://example.com/image.jpg]]")
        (goto-char (point-min))
        (let* ((link (org-element-context))
               (ov (make-overlay (point-min) (point-max))))
          (should (org-media-preview--preview-url
                   ov "https://example.com/image.jpg" link))
          (should (equal called '("https://example.com/image.jpg" nil))))))))

(ert-deftest org-media-preview-preview-url-dispatches-video ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--preview-video)
               (lambda (_ov url _link)
                 (setq called url)
                 t)))
      (with-temp-buffer
        (org-mode)
        (insert "[[https://example.com/video.mp4]]")
        (goto-char (point-min))
        (let* ((link (org-element-context))
               (ov (make-overlay (point-min) (point-max))))
          (should (org-media-preview--preview-url
                   ov "https://example.com/video.mp4" link))
          (should (equal called "https://example.com/video.mp4")))))))

(ert-deftest org-media-preview-at-point-uses-entry-url-property ()
  (with-temp-buffer
    (org-mode)
    (insert "* Post\n:PROPERTIES:\n:URL: https://x.com/u/status/1\n:END:\nBody\n")
    (goto-char (point-max))
    (cl-letf (((symbol-function 'org-media-preview--preview-url)
               (lambda (ov url link &optional _probe)
                 (should-not link)
                 (should (equal url "https://x.com/u/status/1"))
                 (org-media-preview--put-text
                  ov "[loading video preview...]" 'org-media-preview-placeholder
                  nil url 'video)
                 t)))
      (org-media-preview-at-point)
      (should (equal (buffer-string)
                     "* Post\n:PROPERTIES:\n:URL: https://x.com/u/status/1\n:END:\n[loading video preview...]\nBody\n")))))

(ert-deftest org-media-preview-at-point-uses-current-line-url ()
  (with-temp-buffer
    (org-mode)
    (insert "* Post\nplain https://t.co/hfgVt368bB\n")
    (goto-char (point-min))
    (forward-line 1)
    (cl-letf (((symbol-function 'org-media-preview--preview-url)
               (lambda (_ov url link &optional _probe)
                 (should-not link)
                 (should (equal url "https://t.co/hfgVt368bB"))
                 t)))
      (org-media-preview-at-point))))

(ert-deftest org-media-preview-buffer-uses-entry-url-property ()
  (let (called)
    (with-temp-buffer
      (org-mode)
      (insert "* Post\n:PROPERTIES:\n:URL: https://x.com/u/status/1\n:END:\nBody\n")
      (cl-letf (((symbol-function 'org-media-preview--preview-url)
                 (lambda (_ov url link &optional _probe)
                   (should-not link)
                   (setq called url)
                   t)))
        (org-media-preview-buffer)
        (should (equal called "https://x.com/u/status/1"))))))

(ert-deftest org-media-preview-buffer-skips-entry-url-property-when-body-has-url ()
  (let (called)
    (with-temp-buffer
      (org-mode)
      (insert "* Post\n:PROPERTIES:\n:URL: https://x.com/u/status/1\n:END:\nBody https://t.co/hfgVt368bB\n")
      (cl-letf (((symbol-function 'org-media-preview--preview-url)
                 (lambda (_ov url _link &optional _probe)
                   (push url called)
                   t)))
        (org-media-preview-buffer)
        (should (member "https://t.co/hfgVt368bB" called))
        (should-not (member "https://x.com/u/status/1" called))))))

(ert-deftest org-media-preview-buffer-keeps-later-link-positions-stable ()
  (cl-letf (((symbol-function 'org-media-preview--preview-url)
             (lambda (ov url _link &optional _probe)
               (org-media-preview--register-overlay ov url 'image)
               (org-media-preview--put-text
                ov (concat "[preview " url "]")
                'org-media-preview-placeholder nil url 'image)
               t)))
    (with-temp-buffer
      (org-mode)
      (insert "[[https://example.com/a.jpg]]\n[[https://example.com/b.jpg]]\n")
      (org-media-preview-buffer)
      (should (equal
               (buffer-string)
               (concat
                "[[https://example.com/a.jpg]]\n"
                "[preview https://example.com/a.jpg]\n"
                "[[https://example.com/b.jpg]]\n"
                "[preview https://example.com/b.jpg]\n"))))))

(ert-deftest org-media-preview-buffer-scans-plain-urls-in-export-blocks ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--preview-url)
               (lambda (_ov url _link &optional _probe)
                 (push url called)
                 t)))
      (with-temp-buffer
        (org-mode)
        (insert "#+begin_export html\n")
        (insert "<img src=\"https://example.com/a.jpg\">\n")
        (insert "<video src=\"https://example.com/v.mp4\"></video>\n")
        (insert "#+end_export\n")
        (org-media-preview-buffer)
        (should (member "https://example.com/a.jpg" called))
        (should (member "https://example.com/v.mp4" called))))))

(ert-deftest org-media-preview-buffer-does-not-duplicate-org-links ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--preview-url)
               (lambda (_ov url _link &optional _probe)
                 (push url called)
                 t)))
      (with-temp-buffer
        (org-mode)
        (insert "[[https://example.com/a.jpg]]\n")
        (org-media-preview-buffer)
        (should (equal called '("https://example.com/a.jpg")))))))

(ert-deftest org-media-preview-buffer-default-skips-existing-previews ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--preview-url)
               (lambda (ov url _link &optional _probe)
                 (push url called)
                 (org-media-preview--register-overlay ov url 'image)
                 (org-media-preview--put-text
                  ov "[preview]" 'org-media-preview-placeholder nil url 'image)
                 t)))
      (with-temp-buffer
        (org-mode)
        (insert "[[https://example.com/a.jpg]]\n")
        (org-media-preview-buffer)
        (org-media-preview-buffer)
        (should (equal called '("https://example.com/a.jpg")))))))

(ert-deftest org-media-preview-buffer-prefix-refreshes-existing-previews ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--preview-url)
               (lambda (ov url _link &optional _probe)
                 (push url called)
                 (org-media-preview--register-overlay ov url 'image)
                 (org-media-preview--put-text
                  ov "[preview]" 'org-media-preview-placeholder nil url 'image)
                 t)))
      (with-temp-buffer
        (org-mode)
        (insert "[[https://example.com/a.jpg]]\n")
        (org-media-preview-buffer)
        (org-media-preview-buffer t)
        (should (equal called
                       '("https://example.com/a.jpg"
                         "https://example.com/a.jpg")))))))

(ert-deftest org-media-preview-buffer-scans-srcset-markdown-and-og-urls ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--preview-url)
               (lambda (_ov url _link &optional _probe)
                 (push url called)
                 t)))
      (with-temp-buffer
        (org-mode)
        (insert "#+begin_export html\n")
        (insert "<meta property=\"og:image\" content=\"https://example.com/og.jpg?x=1&amp;y=2\">\n")
        (insert "<img srcset=\"https://example.com/a.jpg 1x, https://example.com/b.webp 2x\">\n")
        (insert "#+end_export\n")
        (insert "![alt](https://example.com/c.png)\n")
        (org-media-preview-buffer)
        (should (member "https://example.com/og.jpg?x=1&y=2" called))
        (should (member "https://example.com/a.jpg" called))
        (should (member "https://example.com/b.webp" called))
        (should (member "https://example.com/c.png" called))))))

(ert-deftest org-media-preview-at-point-preserves-other-entry-previews ()
  (cl-letf (((symbol-function 'org-media-preview--preview-url)
             (lambda (ov url _link &optional _probe)
               (org-media-preview--register-overlay ov url 'image)
               (org-media-preview--put-text
                ov (concat "[preview " url "]")
                'org-media-preview-placeholder nil url 'image)
               t)))
    (with-temp-buffer
      (org-mode)
      (insert "* Post\n:PROPERTIES:\n:URL: https://x.com/u/status/1\n:END:\nBody https://t.co/hfgVt368bB\n")
      (goto-char (point-min))
      (search-forward ":END:")
      (org-media-preview-at-point)
      (should (string-match-p
               "\\[preview https://x.com/u/status/1\\]"
               (buffer-string)))
      (goto-char (point-min))
      (search-forward "https://t.co")
      (org-media-preview-at-point)
      (should (string-match-p
               "\\[preview https://x.com/u/status/1\\]"
               (buffer-string)))
      (should (string-match-p
               "\\[preview https://t.co/hfgVt368bB\\]"
               (buffer-string))))))

(ert-deftest org-media-preview-org-link-preview-advice-uses-url-property ()
  (let (previewed original-called)
    (with-temp-buffer
      (org-mode)
      (insert "* Post\n:PROPERTIES:\n:URL: https://x.com/u/status/1\n:END:\nBody\n")
      (goto-char (point-min))
      (search-forward "https")
      (cl-letf (((symbol-function 'org-media-preview--preview-target)
                 (lambda (target &optional probe)
                   (setq previewed
                         (list (plist-get target :url) probe))
                   t)))
        (org-media-preview--org-link-preview-around
         (lambda (&rest _args)
           (setq original-called t))
         'arg)
        (should (equal previewed '("https://x.com/u/status/1" t)))
        (should-not original-called)))))

(ert-deftest org-media-preview-preview-video-uses-found-yt-dlp-command ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--find-executable)
               (lambda (command)
                 (and (equal command "yt-dlp")
                      "/opt/homebrew/bin/yt-dlp")))
              ((symbol-function 'org-media-preview--start-yt-dlp-thumbnail)
               (lambda (_ov url _link command)
                 (setq called (list url command))
                 t)))
      (with-temp-buffer
        (insert "video")
        (let ((ov (make-overlay (point-min) (point-max))))
          (should (org-media-preview--preview-video
                   ov "https://x.com/u/status/1" nil))
          (should (equal called
                         '("https://x.com/u/status/1"
                           "/opt/homebrew/bin/yt-dlp"))))))))

(ert-deftest org-media-preview-yt-dlp-start-failure-discards-preview ()
  (let ((org-buffer (generate-new-buffer " *omp-org*")))
    (unwind-protect
        (let (ov)
          (with-current-buffer org-buffer
            (insert "video")
            (setq ov (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay
             ov "https://x.com/u/status/1" 'video)
            (org-media-preview--put-loading ov "[loading video preview...]"))
          (cl-letf (((symbol-function 'make-process)
                     (lambda (&rest _plist)
                       (error "spawn failed"))))
            (org-media-preview--start-yt-dlp-thumbnail
             ov "https://x.com/u/status/1" nil "/bad/yt-dlp"))
          (should-not (overlay-buffer ov))
          (with-current-buffer org-buffer
            (should (equal (buffer-string) "video"))))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-ffmpeg-start-failure-keeps-play-placeholder ()
  (let ((org-buffer (generate-new-buffer " *omp-org*")))
    (unwind-protect
        (let (ov)
          (with-current-buffer org-buffer
            (insert "video")
            (setq ov (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay
             ov "https://example.com/video.mp4" 'video)
            (org-media-preview--put-loading ov "[loading video preview...]"))
          (cl-letf (((symbol-function 'make-process)
                     (lambda (&rest _plist)
                       (error "spawn failed"))))
            (org-media-preview--start-ffmpeg-thumbnail
             ov "https://example.com/video.mp4" nil "/bad/ffmpeg"))
          (should (overlay-buffer ov))
          (with-current-buffer org-buffer
            (should (string-match-p
                     "\\[play video with .*ffmpeg start failed"
                     (buffer-string)))))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-yt-dlp-invalid-output-discards-preview ()
  (let ((org-buffer (generate-new-buffer " *omp-org*")))
    (unwind-protect
        (let (ov)
          (with-current-buffer org-buffer
            (insert "video")
            (setq ov (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay
             ov "https://x.com/u/status/1" 'video)
            (org-media-preview--put-loading ov "[loading video preview...]"))
          (with-temp-buffer
            (insert "not json")
            (org-media-preview--yt-dlp-handle-success
             ov "https://x.com/u/status/1" nil (current-buffer)))
          (should-not (overlay-buffer ov))
          (with-current-buffer org-buffer
            (should (equal (buffer-string) "video"))
            (should-not (string-match-p "\\[play video" (buffer-string)))))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-yt-dlp-timeout-discards-preview ()
  (let ((org-buffer (generate-new-buffer " *omp-org*"))
        (org-media-preview-retry-count 0)
        proc)
    (unwind-protect
        (let (ov)
          (with-current-buffer org-buffer
            (insert "video")
            (setq ov (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay
             ov "https://x.com/u/status/1" 'video)
            (org-media-preview--put-loading ov "[loading video preview...]"))
          (setq proc (make-process
                      :name "org-media-preview-test-sleep"
                      :command '("sleep" "30")
                      :noquery t))
          (overlay-put ov 'org-media-preview-process proc)
          (process-put proc 'org-media-preview-overlay ov)
          (process-put proc 'org-media-preview-buffers nil)
          (org-media-preview--process-timeout-sentinel proc "yt-dlp")
          (should-not (process-live-p proc))
          (should-not (overlay-buffer ov))
          (with-current-buffer org-buffer
            (should (equal (buffer-string) "video"))
            (should-not (string-match-p "\\[play video" (buffer-string)))))
      (when (and proc (process-live-p proc))
        (delete-process proc))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-yt-dlp-timeout-retries-once ()
  (let ((org-buffer (generate-new-buffer " *omp-org*"))
        (org-media-preview-retry-count 1)
        (org-media-preview-retry-delay 0)
        called proc retry-args retry-function)
    (unwind-protect
        (let (ov)
          (with-current-buffer org-buffer
            (insert "video")
            (setq ov (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay
             ov "https://x.com/u/status/1" 'video)
            (org-media-preview--put-loading ov "[loading video preview...]"))
          (setq proc (make-process
                      :name "org-media-preview-test-sleep"
                      :command '("sleep" "30")
                      :noquery t))
          (process-put proc 'org-media-preview-overlay ov)
          (process-put proc 'org-media-preview-link 'link)
          (process-put proc 'org-media-preview-command "/usr/bin/yt-dlp")
          (process-put proc 'org-media-preview-buffers nil)
          (cl-letf (((symbol-function 'org-media-preview--start-yt-dlp-thumbnail)
                     (lambda (_ov url link command)
                       (setq called (list url link command))
                       t))
                    ((symbol-function 'run-at-time)
                     (lambda (_time _repeat function &rest args)
                       (setq retry-function function
                             retry-args args)
                       'fake-timer))
                    ((symbol-function 'timerp)
                     (lambda (timer)
                       (eq timer 'fake-timer))))
            (org-media-preview--process-timeout-sentinel proc "yt-dlp")
            (should retry-function)
            (apply retry-function retry-args)
            (should-not (process-live-p proc))
            (should (overlay-buffer ov))
            (should (equal called
                           '("https://x.com/u/status/1"
                             link
                             "/usr/bin/yt-dlp")))))
      (when (and proc (process-live-p proc))
        (delete-process proc))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-ffmpeg-timeout-retries-once ()
  (let ((org-buffer (generate-new-buffer " *omp-org*"))
        (org-media-preview-retry-count 1)
        (org-media-preview-retry-delay 0)
        called proc retry-args retry-function)
    (unwind-protect
        (let (ov)
          (with-current-buffer org-buffer
            (insert "video")
            (setq ov (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay
             ov "https://example.com/video.mp4" 'video)
            (org-media-preview--put-loading ov "[loading video preview...]"))
          (setq proc (make-process
                      :name "org-media-preview-test-sleep"
                      :command '("sleep" "30")
                      :noquery t))
          (process-put proc 'org-media-preview-overlay ov)
          (process-put proc 'org-media-preview-link 'link)
          (process-put proc 'org-media-preview-command "/usr/bin/ffmpeg")
          (process-put proc 'org-media-preview-buffers nil)
          (cl-letf (((symbol-function 'org-media-preview--start-ffmpeg-thumbnail)
                     (lambda (_ov url link command)
                       (setq called (list url link command))
                       t))
                    ((symbol-function 'run-at-time)
                     (lambda (_time _repeat function &rest args)
                       (setq retry-function function
                             retry-args args)
                       'fake-timer))
                    ((symbol-function 'timerp)
                     (lambda (timer)
                       (eq timer 'fake-timer))))
            (org-media-preview--process-timeout-sentinel proc "ffmpeg")
            (should retry-function)
            (apply retry-function retry-args)
            (should-not (process-live-p proc))
            (should (overlay-buffer ov))
            (should (equal called
                           '("https://example.com/video.mp4"
                             link
                             "/usr/bin/ffmpeg")))))
      (when (and proc (process-live-p proc))
        (delete-process proc))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-yt-dlp-thumbnail-only-displays-plain-image ()
  (let ((called nil))
    (cl-letf (((symbol-function 'org-media-preview--start-image-fetch)
               (lambda (_ov thumbnail-url _link &optional playable)
                 (setq called (list thumbnail-url playable))
                 t)))
      (with-temp-buffer
        (insert "{\"thumbnail\":\"https://image.example/thumb.jpg\"}")
        (let ((ov (make-overlay (point-min) (point-max))))
          (org-media-preview--yt-dlp-handle-success
           ov "https://x.com/u/status/1" nil (current-buffer)))
        (should (equal called
                       '("https://image.example/thumb.jpg" nil)))))))

(ert-deftest org-media-preview-yt-dlp-no-thumbnail-discards-preview ()
  (let ((org-buffer (generate-new-buffer " *omp-org*")))
    (unwind-protect
        (let (ov)
          (with-current-buffer org-buffer
            (insert "video")
            (setq ov (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay
             ov "https://x.com/u/status/1" 'video)
            (org-media-preview--put-loading ov "[loading video preview...]"))
          (with-temp-buffer
            (insert "{\"title\":\"image-only\"}")
            (org-media-preview--yt-dlp-handle-success
             ov "https://x.com/u/status/1" nil (current-buffer)))
          (should-not (overlay-buffer ov))
          (with-current-buffer org-buffer
            (should (equal (buffer-string) "video"))
            (should-not (string-match-p "\\[play video" (buffer-string)))))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-yt-dlp-video-formats-keep-play-url ()
  (let ((called nil))
    (cl-letf (((symbol-function 'org-media-preview--start-image-fetch)
               (lambda (_ov thumbnail-url _link &optional playable)
                 (setq called (list thumbnail-url playable))
                 t)))
      (with-temp-buffer
        (insert "{\"thumbnail\":\"https://image.example/thumb.jpg\",\"formats\":[{\"url\":\"https://video.example/v.mp4\",\"vcodec\":\"h264\"}]}")
        (let ((ov (make-overlay (point-min) (point-max))))
          (org-media-preview--yt-dlp-handle-success
           ov "https://x.com/u/status/1" nil (current-buffer)))
        (should (equal called
                       '("https://image.example/thumb.jpg"
                         "https://x.com/u/status/1")))))))

(ert-deftest org-media-preview-video-page-without-yt-dlp-discards-preview ()
  (with-temp-buffer
    (insert "video")
    (let ((ov (make-overlay (point-min) (point-max))))
      (cl-letf (((symbol-function 'org-media-preview--find-executable)
                 (lambda (_command) nil)))
        (should (org-media-preview--preview-video
                 ov "https://x.com/u/status/1" nil))
        (should-not (overlay-buffer ov))
        (should (equal (buffer-string) "video"))))))

(ert-deftest org-media-preview-video-thumbnail-keeps-play-url ()
  (cl-letf (((symbol-function 'org-media-preview--url-retrieve)
             (lambda (&rest _args) 'fake-buffer)))
    (with-temp-buffer
      (org-mode)
      (insert "[[https://video.example/watch/1]]")
      (goto-char (point-min))
      (let* ((link (org-element-context))
             (ov (make-overlay (point-min) (point-max))))
        (should (org-media-preview--start-image-fetch
                 ov "https://image.example/thumb.jpg" link
                 "https://video.example/watch/1"))
        (should (equal (overlay-get ov 'org-media-preview-url)
                       "https://video.example/watch/1"))
        (should (eq (overlay-get ov 'org-media-preview-kind)
                    'video-thumbnail))))))

(ert-deftest org-media-preview-video-thumbnail-failure-keeps-play-placeholder ()
  (let ((org-buffer (generate-new-buffer " *omp-org*")))
    (unwind-protect
        (let (ov)
          (with-current-buffer org-buffer
            (insert "video")
            (setq ov (make-overlay (point-min) (point-max))))
          (with-temp-buffer
            (insert "HTTP/1.1 200 OK\nContent-Type: text/plain\n\nnot image")
            (org-media-preview--image-callback
             nil ov "https://video.example/watch/1" nil 'playable))
          (should (equal (overlay-get ov 'org-media-preview-url)
                         "https://video.example/watch/1"))
          (should (eq (overlay-get ov 'org-media-preview-kind) 'video))
          (should (overlay-get ov 'keymap)))
      (when (buffer-live-p org-buffer)
        (kill-buffer org-buffer)))))

(ert-deftest org-media-preview-preview-url-probes-unknown-when-requested ()
  (let (called)
    (cl-letf (((symbol-function 'org-media-preview--probe-url)
               (lambda (_ov url _link)
                 (setq called url)
                 t)))
      (with-temp-buffer
        (org-mode)
        (insert "[[https://example.com/media]]")
        (goto-char (point-min))
        (let* ((link (org-element-context))
               (ov (make-overlay (point-min) (point-max))))
          (should-not (org-media-preview--preview-url
                       ov "https://example.com/media" link))
          (should (org-media-preview--preview-url
                   ov "https://example.com/media" link 'probe))
          (should (equal called "https://example.com/media")))))))

(ert-deftest org-media-preview-clear-range-is-current-buffer-only ()
  (let ((org-media-preview--overlays nil)
        buf-a buf-b ov-a ov-b)
    (unwind-protect
        (progn
          (setq buf-a (generate-new-buffer " *omp-a*")
                buf-b (generate-new-buffer " *omp-b*"))
          (with-current-buffer buf-a
            (insert "aaa")
            (setq ov-a (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay ov-a "https://a.example/i.png" 'image))
          (with-current-buffer buf-b
            (insert "bbb")
            (setq ov-b (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay ov-b "https://b.example/i.png" 'image))
          (with-current-buffer buf-a
            (org-media-preview--clear-range (point-min) (point-max)))
          (should-not (overlay-buffer ov-a))
          (should (overlay-buffer ov-b)))
      (when (buffer-live-p buf-a) (kill-buffer buf-a))
      (when (buffer-live-p buf-b) (kill-buffer buf-b))
      (setq org-media-preview--overlays nil))))

(ert-deftest org-media-preview-clear-without-range-clears-all-buffers ()
  (let ((org-media-preview--overlays nil)
        buf-a buf-b ov-a ov-b)
    (unwind-protect
        (progn
          (setq buf-a (generate-new-buffer " *omp-a*")
                buf-b (generate-new-buffer " *omp-b*"))
          (with-current-buffer buf-a
            (insert "aaa")
            (setq ov-a (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay ov-a "https://a.example/i.png" 'image))
          (with-current-buffer buf-b
            (insert "bbb")
            (setq ov-b (make-overlay (point-min) (point-max)))
            (org-media-preview--register-overlay ov-b "https://b.example/i.png" 'image))
          (org-media-preview-clear)
          (should-not (overlay-buffer ov-a))
          (should-not (overlay-buffer ov-b)))
      (when (buffer-live-p buf-a) (kill-buffer buf-a))
      (when (buffer-live-p buf-b) (kill-buffer buf-b))
      (setq org-media-preview--overlays nil))))

(ert-deftest org-media-preview-url-timeout-does-not-kill-current-buffer ()
  (let ((victim (generate-new-buffer " *omp-victim*"))
        (called nil))
    (unwind-protect
        (with-current-buffer victim
          (org-media-preview--url-timeout
           (list :done nil :timer nil :buffers nil)
           (lambda (status)
             (setq called status)
             (kill-buffer (current-buffer)))
           nil)
          (should (buffer-live-p victim))
          (should (equal called
                         (list :error '(timeout . "URL retrieval timed out")))))
      (when (buffer-live-p victim)
        (kill-buffer victim)))))

(ert-deftest org-media-preview-mode-registers-and-restores-preview-handlers ()
  (let ((old-http (org-link-get-parameter "http" :preview))
        (old-https (org-link-get-parameter "https" :preview)))
    (unwind-protect
        (progn
          (org-media-preview-mode 1)
          (should (eq (org-link-get-parameter "http" :preview)
                      #'org-media-preview--org-link-preview))
          (should (eq (org-link-get-parameter "https" :preview)
                      #'org-media-preview--org-link-preview))
          (org-media-preview-mode -1)
          (should (eq (org-link-get-parameter "http" :preview) old-http))
          (should (eq (org-link-get-parameter "https" :preview) old-https)))
      (org-link-set-parameters "http" :preview old-http)
      (org-link-set-parameters "https" :preview old-https)
      (setq org-media-preview--previous-previews nil
            org-media-preview-mode nil))))

(ert-deftest org-media-preview-play-url-builds-player-command ()
  (let (args)
    (cl-letf (((symbol-function 'executable-find)
               (lambda (_command) "/usr/bin/fake"))
              ((symbol-function 'make-process)
               (lambda (&rest plist)
                 (setq args plist)
                 'fake-process)))
      (let ((org-media-preview-video-player "mpv")
            (org-media-preview-video-player-args '("--no-terminal")))
        (org-media-preview-play-url "https://example.com/video.mp4")
        (should (equal (plist-get args :command)
                       '("/usr/bin/fake" "--no-terminal"
                         "https://example.com/video.mp4")))))))

(ert-deftest org-media-preview-diagnose-at-point-reports-status ()
  (let ((org-media-preview--status-cache (make-hash-table :test #'equal))
        message-text)
    (puthash "https://example.com/a.jpg"
             '(:status request-timeout :message "timed out")
             org-media-preview--status-cache)
    (cl-letf (((symbol-function 'message)
               (lambda (format-string &rest args)
                 (setq message-text (apply #'format format-string args)))))
      (with-temp-buffer
        (org-mode)
        (insert "[[https://example.com/a.jpg]]")
        (goto-char (point-min))
        (search-forward "example")
        (org-media-preview-diagnose-at-point)
        (should (string-match-p "request-timeout: timed out" message-text))))))

(provide 'org-media-preview-test)
;;; org-media-preview-test.el ends here
