;;; ewm-neo.el --- What EWM at cdc46d5 needs to pair Neomacs frames  -*- lexical-binding: t -*-

;; PROTOTYPE (research/wayland-window-system, issue 1743).  Loaded by
;; ewm-start.sh before EWM.  The function body is the workaround posted in
;; that issue on 2027-01-02, which its author ran with EWM's own suite at
;; EWM cdc46d5.  Not run from this script yet.
;;
;; Neomacs gives a frame its Wayland toplevel when the frame is first shown,
;; as GNU's pgtk build does.  EWM pairs frames with surfaces in the order the
;; surfaces appear, and applies the rule "a hidden frame has no toplevel yet"
;; to pgtk only.  Without it, hidden frames are paired with the wrong
;; surfaces.  This needs a Neomacs with upstream #1775; on an older one,
;; start with NO_NEO_SNIPPET=1.
;;
;; It replaces a private function of EWM, so another EWM commit can break it.
;; It does nothing in an editor without the `neo' feature, so a GNU Emacs
;; started through the same script runs EWM's own function.
;;
;; Adding `neo' to `ewm--managed-window-systems' is not done here:
;; ewm-start.sh fetch does that in the clone.

(with-eval-after-load 'ewm-frame
  (when (featurep 'neo)
    (defun ewm--on-make-frame (frame)
      (when (and (ewm--output-managed-p frame) (null (frame-parent frame)))
        (ewm--queue-shown-frames)
        (if (not (frame-visible-p frame))
            (ewm--park-frame frame)
          (setq ewm--frames-in-flight
                (nconc ewm--frames-in-flight (list frame))))))
    ;; So `ewm-start.sh load' can report that the replacement is in place.
    (put 'ewm--on-make-frame 'ewm-neo t)))

;;; ewm-neo.el ends here
