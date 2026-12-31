;;; worker-pool.el --- probes for upstream draft PR eval-exec/neomacs#809 -*- lexical-binding: t; -*-

;; Run on a build of that pull request with the `worker-isolates' feature:
;;
;;   target/release/neomacs -Q --batch -l worker-pool.el
;;
;; Each probe prints NAME and a result.  Where a probe compares the two
;; modes of lisp/neomacs-worker.el the result is (WORKER SERIAL).  There is
;; no GNU Emacs side to these: the API is Neomacs's own.

(require 'neomacs-worker)

;; Two owners, decided at the first task.
(setq neomacs-worker-pool-size 2)

(defmacro wp-probe (name &rest body)
  "Print NAME and the value of BODY, or the error BODY signals."
  (declare (indent 1))
  `(princ (format "%s %S\n" ,name
                  (condition-case err (progn ,@body)
                    (error (list 'signalled (car err)))))))

(defmacro wp-both (&rest body)
  "Evaluate BODY on a worker and then serially; return both values."
  `(list (let ((neomacs-worker--force-serial nil)) ,@body)
         (let ((neomacs-worker--force-serial t)) ,@body)))

(wp-probe "available" (neomacs-worker-available-p))

;; A function of its arguments alone.
(wp-probe "pure-function"
  (wp-both (neomacs-worker-wait* (neomacs-worker-call #'+ 20 22))))

;; One cons passed twice: is it still one object on the other side?
(wp-probe "eq-of-one-cons-passed-twice"
  (wp-both (let ((c (list 42)))
             (neomacs-worker-wait* (neomacs-worker-call #'eq c c)))))

;; Shared structure inside one argument.
(wp-probe "eq-of-shared-structure-in-one-argument"
  (wp-both (let* ((c (list 42)) (pair (cons c c)))
             (neomacs-worker-wait*
              (neomacs-worker-call (lambda (p) (eq (car p) (cdr p))) pair)))))

;; An argument changed between the call and the wait.
(wp-probe "argument-mutated-between-call-and-wait"
  (wp-both (let* ((c (list 'before))
                  (task (neomacs-worker-call #'car c)))
             (setcar c 'after)
             (neomacs-worker-wait* task))))

;; A function that reads a variable the caller has set.
(defvar wp-read-me 'unset)
(setq wp-read-me 'set-by-caller)
(wp-probe "function-reads-callers-global"
  (wp-both (neomacs-worker-wait*
            (neomacs-worker-call
             (lambda () (if (boundp 'wp-read-me) (symbol-value 'wp-read-me) 'unbound))))))

;; A function that sets a variable: does the caller see it afterwards?
(defvar wp-set-me 'untouched)
(wp-probe "function-sets-global"
  (wp-both (progn
             (setq wp-set-me 'untouched)
             (neomacs-worker-wait*
              (neomacs-worker-call (lambda () (set 'wp-set-me 'set-by-task) nil)))
             wp-set-me)))

;; What one task leaves in its owner, seen by later tasks.  Twelve tasks
;; over two owners: the distinct answers, sorted.
(wp-probe "owner-state-seen-by-later-tasks"
  (let ((neomacs-worker--force-serial nil))
    (neomacs-worker-wait*
     (neomacs-worker-call (lambda () (set 'wp-left-behind 'left-by-first) nil)))
    (let (seen)
      (dotimes (_ 12)
        (cl-pushnew
         (neomacs-worker-wait*
          (neomacs-worker-call
           (lambda () (if (boundp 'wp-left-behind)
                          (symbol-value 'wp-left-behind)
                        'fresh))))
         seen))
      (sort seen (lambda (a b) (string< (symbol-name a) (symbol-name b)))))))

;; With :fallback t, a function that appends a line to a file and returns
;; something that cannot be copied back.  How many lines?
(defun wp-lines (file)
  (with-temp-buffer
    (insert-file-contents file)
    (count-lines (point-min) (point-max))))

(wp-probe "fallback-after-result-refused-lines-written"
  (wp-both (let ((file (make-temp-file "wp-result")))
             (unwind-protect
                 (progn
                   (neomacs-worker-pmap
                    (lambda (f)
                      (write-region "ran\n" nil f t 'silent)
                      (current-buffer))
                    (list file) :fallback t)
                   (wp-lines file))
               (delete-file file)))))

;; The same without :fallback: what the caller is told, and lines written.
(wp-probe "result-refused-without-fallback"
  (let ((neomacs-worker--force-serial nil)
        (file (make-temp-file "wp-nofb")))
    (unwind-protect
        (list (condition-case err
                  (progn (neomacs-worker-pmap
                          (lambda (f)
                            (write-region "ran\n" nil f t 'silent)
                            (current-buffer))
                          (list file))
                         'returned)
                (error (car err)))
              (wp-lines file))
      (delete-file file))))

;; With :fallback t, an argument that cannot be copied in.
(wp-probe "fallback-after-argument-refused-lines-written"
  (wp-both (let ((file (make-temp-file "wp-arg")))
             (unwind-protect
                 (progn
                   (neomacs-worker-pmap
                    (lambda (pair)
                      (write-region "ran\n" nil (car pair) t 'silent)
                      1)
                    (list (cons file (current-buffer))) :fallback t)
                   (wp-lines file))
               (delete-file file)))))

;; A string with text properties.
(wp-probe "propertized-string-argument"
  (let ((neomacs-worker--force-serial nil))
    (let ((s (neomacs-worker-wait*
              (neomacs-worker-call #'identity (propertize "a" 'face 'bold)))))
      (list s (text-properties-at 0 s)))))

;; Does a timer run while the main isolate is in neomacs-worker-wait?
(wp-probe "timer-during-worker-wait"
  (let ((neomacs-worker--force-serial nil)
        (fired nil) in-wait)
    (run-at-time 0 nil (lambda () (setq fired t)))
    (neomacs-worker-wait (neomacs-worker-run (lambda () (sleep-for 0.3) nil)))
    (setq in-wait fired)
    (sit-for 0.1)
    (list 'during-wait in-wait 'after-sit-for fired)))

;; Four tasks of 0.4 s each through pmap, on two owners.  Elapsed time in
;; tenths of a second: about 16 if one at a time, about 8 if two at a time.
(wp-probe "pmap-four-tasks-elapsed-tenths"
  (let ((neomacs-worker--force-serial nil)
        (start (float-time)))
    (neomacs-worker-pmap (lambda (x) (sleep-for 0.4) x) '(1 2 3 4))
    (round (* 10 (- (float-time) start)))))

;; The same four tasks, all started before any is waited for.
(wp-probe "run-then-wait-four-tasks-elapsed-tenths"
  (let ((start (float-time))
        (tasks (mapcar (lambda (x)
                         (neomacs-worker-run (lambda (y) (sleep-for 0.4) y) x))
                       '(1 2 3 4))))
    (neomacs-worker-wait tasks)
    (round (* 10 (- (float-time) start)))))

;;; worker-pool.el ends here
