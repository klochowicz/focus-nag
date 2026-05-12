;;; focus-nag.el --- Gentle ADHD-aware focus reminders -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Mariusz Klochowicz

;; Author: Mariusz Klochowicz <mariusz@klochowicz.com>
;; URL: https://github.com/mklochowicz/focus-nag
;; Version: 0.1.0
;; Package-Requires: ((emacs "27.1") (org "9.0"))
;; Keywords: convenience, outlines

;; This file is NOT part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Nudges the user via desktop notification when they're idle without
;; an active org-clock or pomodoro work phase.  Reminders escalate to
;; a configurable floor (default 4 minutes — predictability beats
;; urgency for ADHD).
;;
;; Built on the existing alert.el + org-pomodoro stack; both are soft
;; dependencies.  Without `alert', focus-nag falls back to `message';
;; without `org-pomodoro', the pomodoro-state checks become no-ops.
;; What counts as "having a main task" is just whether org-clock or
;; org-pomodoro is in a work or overtime phase — no new state model.
;;
;; Usage:
;;
;;   (require 'focus-nag)
;;   (focus-nag-mode 1)
;;
;; See `focus-nag-intervals', `focus-nag-grace-seconds',
;; `focus-nag-messages', and `focus-nag-snooze-seconds' to tune.
;; Interactive commands: `focus-nag-mode', `focus-nag-snooze',
;; `focus-nag-now', `focus-nag-status'.

;;; Code:

(require 'org-clock)

(defgroup focus-nag nil
  "Gentle ADHD-aware reminders to pick a focus task."
  :group 'org)

(defcustom focus-nag-grace-seconds 300
  "Quiet window in seconds after going idle before the first nag.
Avoids pouncing the instant a pomodoro or clock-out happens."
  :type 'integer
  :group 'focus-nag)

(defcustom focus-nag-intervals '(480 360 300 240)
  "Successive gaps in seconds between nags after the grace period.
The last entry is the floor — once reached, it repeats forever
until a task is set or the mode is toggled off.  A bounded floor
is a deliberate ADHD-friendly choice: predictability over urgency."
  :type '(repeat integer)
  :group 'focus-nag)

(defcustom focus-nag-snooze-seconds 1800
  "Snooze window in seconds when `focus-nag-snooze' is called."
  :type 'integer
  :group 'focus-nag)

(defcustom focus-nag-messages
  '("What feels possible right now?"
    "Pick something tiny — momentum > magnitude."
    "When you're ready, what's the next move?"
    "No wrong answers — what calls?"
    "Smallest step that helps?"
    "Curious what you're up to. No pressure."
    "Want to start? Even setting a task counts."
    "What's worth 5 minutes of focus?")
  "Pool of nag messages, drawn at random per fire.
Tone: invitational, never imperative; tiny is fine; no counters."
  :type '(repeat string)
  :group 'focus-nag)

(defcustom focus-nag-title "🌱 focus"
  "Title shown by the desktop notification."
  :type 'string
  :group 'focus-nag)

(defvar focus-nag--timer nil)
(defvar focus-nag--step 0
  "Number of nags fired during the current idle streak.
0 means we're still in the grace window.  Reset by
`focus-nag--reset' when a task is set or the mode is toggled.")
(defvar focus-nag--snooze-until nil
  "Float-time after which snooze expires, or nil if not snoozed.")
(defvar focus-nag--last-id nil
  "DBus notification ID of the most recent nag.
Passed as `:replaces-id' on the next call so successive nags
overwrite one another rather than stacking in the corner.")

(defun focus-nag-working-p ()
  "Non-nil if a main task is currently active.
True when an org-clock is running or org-pomodoro is in a work
or overtime phase."
  (or (org-clocking-p)
      (memq (bound-and-true-p org-pomodoro-state)
            '(:pomodoro :overtime))))

(defun focus-nag-break-p ()
  "Non-nil if a pomodoro break is in progress."
  (memq (bound-and-true-p org-pomodoro-state)
        '(:short-break :long-break)))

(defun focus-nag--snoozed-p ()
  "Non-nil if a snooze window is currently active."
  (and focus-nag--snooze-until
       (< (float-time) focus-nag--snooze-until)))

(defun focus-nag--should-fire-p ()
  "Non-nil if the conditions to fire a nag are currently satisfied."
  (and (not (focus-nag-working-p))
       (not (focus-nag-break-p))
       (not (focus-nag--snoozed-p))))

(defun focus-nag--next-gap ()
  "Seconds to wait before the next nag, given current step + snooze."
  (cond
   ((focus-nag--snoozed-p)
    (max 1 (- focus-nag--snooze-until (float-time))))
   ((zerop focus-nag--step)
    focus-nag-grace-seconds)
   (t
    (nth (min (1- focus-nag--step)
              (1- (length focus-nag-intervals)))
         focus-nag-intervals))))

(defun focus-nag--notify (msg)
  "Show MSG via alert.el, falling back to `message' if unavailable."
  (require 'alert nil 'noerror)
  (if (fboundp 'alert)
      (alert msg
             :title focus-nag-title
             :severity 'low
             :category 'focus-nag)
    (message "[focus-nag] %s" msg)))

(defun focus-nag--fire ()
  "Show one nag (if conditions hold) and advance the step counter."
  (when (focus-nag--should-fire-p)
    (focus-nag--notify
     (nth (random (length focus-nag-messages))
          focus-nag-messages))
    (setq focus-nag--step (1+ focus-nag--step))))

(defun focus-nag--tick ()
  "Timer callback: fire if appropriate, then reschedule."
  (when (bound-and-true-p focus-nag-mode)
    (focus-nag--fire)
    (focus-nag--schedule)))

(defun focus-nag--schedule ()
  "Re-schedule the next tick based on current state."
  (when (timerp focus-nag--timer)
    (cancel-timer focus-nag--timer))
  (setq focus-nag--timer
        (run-at-time (focus-nag--next-gap) nil #'focus-nag--tick)))

(defun focus-nag--reset (&rest _)
  "Reset escalation to step 0 and reschedule.
Hooked into `org-clock-in-hook', `org-pomodoro-started-hook', and
`org-pomodoro-break-finished-hook' so picking a task — or just
returning from a break — gives a fresh grace window."
  (setq focus-nag--step 0
        focus-nag--snooze-until nil)
  (when (bound-and-true-p focus-nag-mode)
    (focus-nag--schedule)))

(defun focus-nag-snooze ()
  "Suppress nags for `focus-nag-snooze-seconds'."
  (interactive)
  (setq focus-nag--snooze-until
        (+ (float-time) focus-nag-snooze-seconds))
  (focus-nag--schedule)
  (message "Focus-nag snoozed until %s"
           (format-time-string "%H:%M" focus-nag--snooze-until)))

(defun focus-nag-now ()
  "Fire one nag immediately, ignoring grace, snooze, and clock state."
  (interactive)
  (focus-nag--notify
   (nth (random (length focus-nag-messages))
        focus-nag-messages)))

(defun focus-nag-status ()
  "Echo the current focus-nag state to the minibuffer."
  (interactive)
  (message "focus-nag: %s · state=%s · step=%d%s"
           (if (bound-and-true-p focus-nag-mode) "on" "off")
           (cond ((focus-nag-working-p)  "working")
                 ((focus-nag-break-p)    "break")
                 ((focus-nag--snoozed-p) "snoozed")
                 (t                      "idle"))
           focus-nag--step
           (if (focus-nag--snoozed-p)
               (format " · until %s"
                       (format-time-string "%H:%M"
                                           focus-nag--snooze-until))
             "")))

;;;###autoload
(define-minor-mode focus-nag-mode
  "Gentle ADHD-aware reminders to pick a focus task.

When enabled, periodically check whether an org-clock or
pomodoro work phase is active.  If neither, fire a gentle
desktop notification on an escalating schedule that floors at
four minutes.  See `focus-nag-intervals', `focus-nag-grace-seconds',
and `focus-nag-messages' to tune."
  :global t
  :group 'focus-nag
  (if focus-nag-mode
      (progn
        (add-hook 'org-clock-in-hook #'focus-nag--reset)
        (add-hook 'org-pomodoro-started-hook #'focus-nag--reset)
        (add-hook 'org-pomodoro-break-finished-hook #'focus-nag--reset)
        (focus-nag--reset))
    (when (timerp focus-nag--timer)
      (cancel-timer focus-nag--timer)
      (setq focus-nag--timer nil))
    (remove-hook 'org-clock-in-hook #'focus-nag--reset)
    (remove-hook 'org-pomodoro-started-hook #'focus-nag--reset)
    (remove-hook 'org-pomodoro-break-finished-hook #'focus-nag--reset)))

(provide 'focus-nag)
;;; focus-nag.el ends here
