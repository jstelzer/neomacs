;;; probe.el --- Record what an Emacs tells Lisp about its window system  -*- lexical-binding: t -*-

;; Read-only.  Loads no package and changes no setting.  Works in GNU Emacs
;; and in Neomacs.
;;
;; Batch:  EDITOR -Q --batch -l probe.el
;;         prints the record to stdout.
;; GUI:    WSPROBE_OUT=/path/to/file EDITOR -Q -l probe.el
;;         writes the record once the first frame exists, then exits.

(defconst wsprobe-features
  '(neo x pgtk pwayl gtk ns w32 haiku android cairo harfbuzz xinput2
    x-toolkit motif lucid dbusbind xwidget-internal dynamic-modules
    neo-win x-win pgtk-win term/common-win)
  "Features a package may test to learn the window system.")

(defconst wsprobe-functions
  '(x-create-frame x-display-list x-open-connection x-close-connection
    x-server-vendor x-server-version x-display-pixel-width
    x-selection-exists-p x-get-selection-internal x-own-selection-internal
    x-window-property x-change-window-property x-send-client-message
    x-wm-set-size-hint x-hide-tip x-show-tip x-export-frames
    x-gtk-debug x-select-font x-file-dialog x-focus-frame
    pgtk-backend-display-class pgtk-own-selection-internal
    pgtk-get-selection-internal pgtk-selection-exists-p
    pgtk-set-monitor-scale-factor pgtk-get-page-setup pgtk-print-frames-dialog
    pgtk-use-im-context pgtk-register-dnd-targets pgtk-drop-finish
    gui-backend-get-selection gui-backend-set-selection
    gui-backend-selection-exists-p window-system-initialization
    handle-args-function frame-creation-function
    set-frame-window-state-change module-load make-frame-on-display
    frame-geometry frame-edges display-monitor-attributes-list)
  "Functions whose presence differs between GNU's X and PGTK builds,
plus a few that a compositor package relies on.")

(defconst wsprobe-variables
  '(x-gtk-use-system-tooltips x-gtk-use-native-input x-gtk-resize-child-frames
    x-use-underline-position-properties x-wait-for-event-timeout
    x-fast-protocol-requests x-dnd-fix-motif-leave x-input-grab-touch-events
    pgtk-wait-for-event-timeout pgtk-use-im-context-on-new-connection
    pgtk-keysym-table pgtk-selection-timeout
    frame-resize-pixelwise frame-inhibit-implied-resize
    initial-window-system window-system-version)
  "Variables whose presence differs between GNU's X and PGTK builds.")

(defun wsprobe--line (key value)
  (format "%-46s %S\n" key value))

(defun wsprobe--safe (thunk)
  (condition-case err (funcall thunk) (error (list 'signalled (car err)))))

(defun wsprobe-record ()
  "Return the record as a string."
  (let ((frame (selected-frame)))
    (concat
     (wsprobe--line "emacs-version" emacs-version)
     (wsprobe--line "system-configuration" system-configuration)
     (wsprobe--line "system-configuration-features"
                    (bound-and-true-p system-configuration-features))
     (wsprobe--line "env WAYLAND_DISPLAY set" (and (getenv "WAYLAND_DISPLAY") t))
     (wsprobe--line "env DISPLAY set" (and (getenv "DISPLAY") t))
     (wsprobe--line "env XDG_SESSION_TYPE" (getenv "XDG_SESSION_TYPE"))
     (wsprobe--line "env XDG_CURRENT_DESKTOP" (getenv "XDG_CURRENT_DESKTOP"))
     (wsprobe--line "noninteractive" noninteractive)
     "\n"
     (wsprobe--line "window-system (variable)" window-system)
     (wsprobe--line "initial-window-system" initial-window-system)
     (wsprobe--line "(window-system)" (wsprobe--safe #'window-system))
     (wsprobe--line "(framep (selected-frame))" (framep frame))
     (wsprobe--line "(framep-on-display)" (wsprobe--safe #'framep-on-display))
     (wsprobe--line "(frame-live-p frame)" (frame-live-p frame))
     (wsprobe--line "(terminal-live-p nil)" (wsprobe--safe (lambda () (terminal-live-p nil))))
     (wsprobe--line "(display-graphic-p)" (wsprobe--safe #'display-graphic-p))
     (wsprobe--line "frame parameter window-system"
                    (frame-parameter frame 'window-system))
     (wsprobe--line "frame parameter display set"
                    (and (frame-parameter frame 'display) t))
     (wsprobe--line "frame parameter window-id type"
                    (type-of (frame-parameter frame 'window-id)))
     (wsprobe--line "frame parameter outer-window-id type"
                    (type-of (frame-parameter frame 'outer-window-id)))
     (wsprobe--line "(terminal-name) shape"
                    (wsprobe--safe
                     (lambda ()
                       (let ((name (terminal-name)))
                         (cond ((not (stringp name)) name)
                               ((string-match-p "\\`wayland" name) "wayland-*")
                               ((string-match-p "\\`:[0-9]" name) ":N")
                               (t "other"))))))
     (wsprobe--line "(x-server-vendor)"
                    (if (fboundp 'x-server-vendor)
                        (wsprobe--safe #'x-server-vendor)
                      'not-fboundp))
     (wsprobe--line "(pgtk-backend-display-class)"
                    (if (fboundp 'pgtk-backend-display-class)
                        (wsprobe--safe #'pgtk-backend-display-class)
                      'not-fboundp))
     (wsprobe--line "window-system-initialization-alist keys"
                    (and (boundp 'window-system-initialization-alist)
                         (mapcar #'car window-system-initialization-alist)))
     "\n"
     (mapconcat (lambda (f) (wsprobe--line (format "(featurep '%s)" f) (featurep f)))
                wsprobe-features "")
     "\n"
     (mapconcat (lambda (f) (wsprobe--line (format "(fboundp '%s)" f) (and (fboundp f) t)))
                wsprobe-functions "")
     "\n"
     (mapconcat (lambda (v) (wsprobe--line (format "(boundp '%s)" v) (boundp v)))
                wsprobe-variables ""))))

(defun wsprobe-write-and-exit ()
  (let ((out (getenv "WSPROBE_OUT")))
    (with-temp-file out (insert (wsprobe-record)))
    (kill-emacs 0)))

(cond
 (noninteractive (princ (wsprobe-record)))
 ((getenv "WSPROBE_OUT")
  ;; After startup, so the initial frame and its terminal exist.
  (add-hook 'emacs-startup-hook
            (lambda () (run-with-timer 1 nil #'wsprobe-write-and-exit))))
 (t (with-current-buffer (get-buffer-create "*wsprobe*")
      (erase-buffer)
      (insert (wsprobe-record))
      (display-buffer (current-buffer)))))

;;; probe.el ends here
