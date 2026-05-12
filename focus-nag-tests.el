;;; focus-nag-tests.el --- Tests for focus-nag -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Mariusz Klochowicz
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; ERT tests for focus-nag.  Run with `eldev test', or inside Emacs:
;;
;;   M-x load-file RET focus-nag-tests.el RET
;;   M-x ert RET t RET
;;
;; All timing-sensitive behaviour is exercised by stubbing `float-time'
;; and `run-at-time' so no real timer is scheduled and no wall clock
;; is read.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'focus-nag)

;; `org-pomodoro' is a soft dep — without it, `org-pomodoro-state' is
;; never declared.  The production code uses `bound-and-true-p' which
;; falls back to nil; under lexical-binding, a `let' on an undeclared
;; symbol creates a lexical binding that `boundp' cannot see.  Declare
;; the symbol here so test bindings become dynamic and visible.
(defvar org-pomodoro-state nil)

(ert-deftest focus-nag-test--next-gap-returns-grace-at-step-0 ()
  "Step 0 (still in grace window) returns `focus-nag-grace-seconds'."
  (let ((focus-nag-grace-seconds 300)
        (focus-nag-intervals '(480 360 300 240))
        (focus-nag--step 0)
        (focus-nag--snooze-until nil))
    (should (= 300 (focus-nag--next-gap)))))

(ert-deftest focus-nag-test--next-gap-escalates-and-floors ()
  "Step 1..N indexes into intervals; once past the end, the last entry
\(the floor) repeats forever.  This is the core ADHD-predictability
property of the package."
  (let ((focus-nag-grace-seconds 300)
        (focus-nag-intervals '(480 360 300 240))
        (focus-nag--snooze-until nil))
    (let ((focus-nag--step 1))   (should (= 480 (focus-nag--next-gap))))
    (let ((focus-nag--step 2))   (should (= 360 (focus-nag--next-gap))))
    (let ((focus-nag--step 3))   (should (= 300 (focus-nag--next-gap))))
    (let ((focus-nag--step 4))   (should (= 240 (focus-nag--next-gap))))
    (let ((focus-nag--step 5))   (should (= 240 (focus-nag--next-gap))))
    (let ((focus-nag--step 100)) (should (= 240 (focus-nag--next-gap))))))

(ert-deftest focus-nag-test--snoozed-p-respects-window ()
  "Snooze is active iff `focus-nag--snooze-until' is in the future."
  (cl-letf (((symbol-function 'float-time) (lambda () 1000.0)))
    (let ((focus-nag--snooze-until nil))
      (should-not (focus-nag--snoozed-p)))
    (let ((focus-nag--snooze-until 1500.0))
      (should (focus-nag--snoozed-p)))
    (let ((focus-nag--snooze-until 500.0))
      (should-not (focus-nag--snoozed-p)))))

(ert-deftest focus-nag-test--working-p-tracks-clock-and-pomodoro ()
  "A main task is active when org-clock runs or pomodoro is in a work
or overtime phase.  Breaks do not count as working."
  (cl-letf (((symbol-function 'org-clocking-p) (lambda () nil)))
    (let ((org-pomodoro-state nil))
      (should-not (focus-nag-working-p)))
    (let ((org-pomodoro-state :pomodoro))
      (should (focus-nag-working-p)))
    (let ((org-pomodoro-state :overtime))
      (should (focus-nag-working-p)))
    (let ((org-pomodoro-state :short-break))
      (should-not (focus-nag-working-p))))
  (cl-letf (((symbol-function 'org-clocking-p) (lambda () t)))
    (let ((org-pomodoro-state nil))
      (should (focus-nag-working-p)))))

(ert-deftest focus-nag-test--break-p-only-true-on-breaks ()
  "`focus-nag-break-p' is non-nil only during short or long breaks."
  (let ((org-pomodoro-state :short-break))
    (should (focus-nag-break-p)))
  (let ((org-pomodoro-state :long-break))
    (should (focus-nag-break-p)))
  (let ((org-pomodoro-state :pomodoro))
    (should-not (focus-nag-break-p)))
  (let ((org-pomodoro-state nil))
    (should-not (focus-nag-break-p))))

(ert-deftest focus-nag-test--reset-clears-state ()
  "Reset zeroes the step counter and clears the snooze, regardless of
mode state.  When mode is off, no timer should be scheduled."
  (cl-letf (((symbol-function 'run-at-time)
             (lambda (&rest _) (error "run-at-time must not fire here"))))
    (let ((focus-nag-mode nil)
          (focus-nag--step 5)
          (focus-nag--snooze-until 12345.0))
      (focus-nag--reset)
      (should (zerop focus-nag--step))
      (should-not focus-nag--snooze-until))))

(provide 'focus-nag-tests)
;;; focus-nag-tests.el ends here
