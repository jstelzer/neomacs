;;; reentry.el --- where GNU Emacs lets other Lisp run inside a command  -*- lexical-binding: t -*-

;; Each probe prints one line: NAME RESULT.  Run in batch on the attested
;; oracle; the results fix the yield points the serialized baseline model
;; may assume.  Nothing here is a model: these are observations.

(defvar probe-v 'global)

(defmacro probe (name &rest body)
  (declare (indent 1))
  `(princ (format "%s %S\n" ,name
                  (condition-case err (progn ,@body)
                    (error (list 'error err))))))

;; A due timer does not run during straight-line Lisp.
(probe "timer-not-in-computation"
  (let (log)
    (run-at-time 0 nil (lambda () (push 'timer log)))
    (push 'before log)
    (let ((n 0)) (dotimes (_ 2000000) (setq n (1+ n))))
    (push 'after log)
    (prog1 (reverse log) (sit-for 0.05))))

;; It runs inside a wait.
(probe "timer-in-sit-for"
  (let (log)
    (run-at-time 0 nil (lambda () (push 'timer log)))
    (push 'before log)
    (sit-for 0.05)
    (push 'after log)
    (reverse log)))

(probe "timer-in-sleep-for"
  (let (log)
    (run-at-time 0 nil (lambda () (push 'timer log)))
    (push 'before log)
    (sleep-for 0.05)
    (push 'after log)
    (reverse log)))

(probe "timer-in-accept-process-output"
  (let (log)
    (run-at-time 0 nil (lambda () (push 'timer log)))
    (push 'before log)
    (accept-process-output nil 0.05)
    (push 'after log)
    (reverse log)))

;; A timer that runs inside a wait sees the waiting command's dynamic
;; bindings and current buffer, and what it changes stays changed.
(probe "timer-sees-dynamic-binding"
  (let (seen)
    (run-at-time 0 nil (lambda () (setq seen probe-v)))
    (let ((probe-v 'command)) (sit-for 0.05))
    seen))

(probe "timer-setq-inside-binding-is-undone-at-exit"
  (progn
    (setq probe-v 'global)
    (run-at-time 0 nil (lambda () (setq probe-v 'timer)))
    (list (let ((probe-v 'command)) (sit-for 0.05) probe-v)
          probe-v)))

(probe "timer-sees-current-buffer"
  (let (seen)
    (run-at-time 0 nil (lambda () (setq seen (buffer-name))))
    (with-temp-buffer
      (rename-buffer "probe-command-buffer")
      (sit-for 0.05))
    seen))

(probe "timer-set-buffer-does-not-leak"
  (let ((other (generate-new-buffer "probe-other")))
    (run-at-time 0 nil (lambda () (set-buffer other)))
    (with-temp-buffer
      (rename-buffer "probe-command-buffer-2")
      (sit-for 0.05)
      (prog1 (buffer-name) (kill-buffer other)))))

(probe "timer-edit-visible-after-wait"
  (with-temp-buffer
    (let ((buf (current-buffer)))
      (insert "a")
      (run-at-time 0 nil (lambda () (with-current-buffer buf (insert "T"))))
      (sit-for 0.05)
      (insert "b")
      (buffer-string))))

;; Process filters run inside a wait, not during computation.
(probe "filter-in-accept-process-output"
  (let* (log
         (p (make-process :name "probe-echo" :command '("/bin/echo" "x")
                          :connection-type 'pipe :noquery t
                          :filter (lambda (_p s) (push (list 'filter s) log))
                          :sentinel #'ignore)))
    (push 'before log)
    (let ((n 0)) (dotimes (_ 2000000) (setq n (1+ n))))
    (push 'computed log)
    (while (accept-process-output p 0.2))
    (push 'after log)
    (reverse log)))

;; A timer does not run inside another timer's straight-line body, but does
;; inside a wait in it.
(probe "timer-nested-in-timer-wait"
  (let (log)
    (run-at-time 0 nil (lambda ()
                         (push 'outer-start log)
                         (run-at-time 0 nil (lambda () (push 'inner log)))
                         (sit-for 0.05)
                         (push 'outer-end log)))
    (sit-for 0.2)
    (reverse log)))

;; Lisp threads: one at a time, switching only at yields and blocking calls.
(probe "thread-does-not-run-until-yield"
  (let (log)
    (let ((th (make-thread (lambda () (push 'thread log)))))
      (push 'main-1 log)
      (let ((n 0)) (dotimes (_ 2000000) (setq n (1+ n))))
      (push 'main-2 log)
      (thread-join th)
      (push 'main-3 log)
      (reverse log))))

;; The only place the main thread gives up the lock here is sit-for, and it
;; keeps calling it until the thread has run or 200 calls have gone by.  The
;; last element says whether the thread ran before the bound.
(probe "thread-runs-in-sit-for"
  (let (log (n 0))
    (let ((th (make-thread (lambda () (push 'thread log)))))
      (push 'before log)
      (while (and (not (memq 'thread log)) (< n 200))
        (sit-for 0.01)
        (setq n (1+ n)))
      (push 'after log)
      (thread-join th)
      (list (reverse log) (< n 200)))))

(probe "thread-does-not-inherit-dynamic-binding"
  (let (seen)
    (let ((probe-v 'command))
      (thread-join (make-thread (lambda () (setq seen probe-v)))))
    seen))

;; Handshake: the main thread reads only once the other thread has said it
;; is inside its let, and that thread stays there until released.
(probe "thread-let-binding-is-thread-local"
  (let (seen inside release)
    (setq probe-v 'global)
    (let ((th (make-thread (lambda ()
                             (let ((probe-v 'thread))
                               (setq inside probe-v)
                               (while (not release) (thread-yield)))))))
      (while (not inside) (thread-yield))
      (setq seen probe-v)
      (setq release t)
      (thread-join th)
      (list inside seen))))

(probe "thread-setq-of-global-is-shared"
  (progn
    (setq probe-v 'global)
    (thread-join (make-thread (lambda () (setq probe-v 'thread))))
    probe-v))

(probe "thread-current-buffer-is-thread-local"
  (let (seen)
    (with-temp-buffer
      (rename-buffer "probe-main-buffer")
      (thread-join (make-thread (lambda () (setq seen (buffer-name)))))
      (list seen (buffer-name)))))

(probe "thread-shares-object-identity"
  (let* ((cell (list 1)) seen)
    (thread-join (make-thread (lambda () (setcar cell 2) (setq seen cell))))
    (list (car cell) (eq seen cell))))

(probe "thread-interleaves-at-yield"
  (let (log)
    (let ((th (make-thread (lambda ()
                             (push 't1 log) (thread-yield)
                             (push 't2 log) (thread-yield)
                             (push 't3 log)))))
      (push 'm1 log) (thread-yield)
      (push 'm2 log) (thread-yield)
      (push 'm3 log)
      (thread-join th)
      (reverse log))))

;; Hooks run synchronously, inside the edit, in the editing command's context.
(probe "after-change-runs-inside-insert"
  (with-temp-buffer
    (let (log)
      (add-hook 'after-change-functions
                (lambda (b e _l) (push (list 'hook (buffer-substring b e)) log)) nil t)
      (push 'before log)
      (insert "x")
      (push 'after log)
      (reverse log))))

;; A timer and the command it interrupts hold the same object: the timer's
;; mutation is what the command reads after the wait.
(probe "timer-mutates-shared-object"
  (let* ((cell (list 1)) seen)
    (run-at-time 0 nil (lambda () (setq seen (car cell)) (setcar cell 2)))
    (setcar cell 'command)
    (sit-for 0.05)
    (list seen (car cell))))

;; A thread's mutation is visible to the main thread at its next read, with
;; no join in between.
(probe "thread-mutation-visible-after-yield"
  (let* ((cell (list 1)) (before (car cell)) done)
    (make-thread (lambda () (setcar cell 2) (setq done t)))
    (while (not done) (thread-yield))
    (list before (car cell))))

;; Change hooks.  An error in after-change-functions leaves the edit in the
;; buffer and ends the code that made it.
(probe "after-change-error-leaves-edit"
  (with-temp-buffer
    (let* ((after-change-functions (list (lambda (&rest _) (error "boom"))))
           (r (condition-case nil (progn (insert "x") 'completed)
                (error 'signalled))))
      (list r (buffer-string) after-change-functions))))

;; An error in before-change-functions comes before the edit.
(probe "before-change-error-prevents-edit"
  (with-temp-buffer
    (let* ((before-change-functions (list (lambda (&rest _) (error "boom"))))
           (r (condition-case nil (progn (insert "x") 'completed)
                (error 'signalled))))
      (list r (buffer-string) before-change-functions))))

;; A hook that waits lets a timer run inside the edit.
(probe "after-change-hook-wait-runs-timer"
  (with-temp-buffer
    (let (log (n 0))
      (run-at-time 0 nil (lambda () (push 'timer log)))
      (add-hook 'after-change-functions
                (lambda (&rest _)
                  (push 'hook-start log)
                  (while (and (not (memq 'timer log)) (< n 200))
                    (sit-for 0.01) (setq n (1+ n)))
                  (push 'hook-end log))
                nil t)
      (push 'before log)
      (insert "x")
      (push 'after log)
      (list (reverse log) (buffer-string)))))

;; A before-change hook that waits lets a timer edit the buffer between the
;; hook and the edit it announces.  Both edits survive.
(probe "before-change-hook-wait-timer-edit"
  (with-temp-buffer
    (let ((buf (current-buffer)) fired (n 0))
      (insert "a")
      (run-at-time 0 nil (lambda ()
                           (with-current-buffer buf
                             (save-excursion (goto-char (point-max)) (insert "T")))
                           (setq fired t)))
      (add-hook 'before-change-functions
                (lambda (&rest _)
                  (while (and (not fired) (< n 200))
                    (sit-for 0.01) (setq n (1+ n))))
                nil t)
      (insert "x")
      (list fired (buffer-string)))))

;; An error in a timer ends the timer, not the command waiting on it.
(probe "timer-error-is-contained"
  (let (log (n 0))
    (run-at-time 0 nil (lambda () (push 'timer-start log) (error "boom")
                         (push 'timer-not-reached log)))
    (push 'before log)
    (while (and (not (memq 'timer-start log)) (< n 200))
      (sit-for 0.01) (setq n (1+ n)))
    (push 'after log)
    (reverse log)))

;; condition-case: the handler runs with the bindings made inside the
;; protected form undone, and the code after it goes on.
(probe "condition-case-unwinds-inner-binding"
  (progn
    (setq probe-v 'global)
    (let ((probe-v 'outer) log)
      (push (condition-case nil
                (let ((probe-v 'inner)) (error "boom"))
              (error probe-v))
            log)
      (push probe-v log)
      (reverse log))))

(probe "emacs-version" emacs-version)
