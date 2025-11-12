;; Decentralized Background Check Service
;; A secure platform for verified background checks on the blockchain

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-expired (err u105))
(define-constant err-insufficient-payment (err u106))
(define-constant err-invalid-params (err u107))

;; Data Variables
(define-data-var check-fee uint u1000000) ;; 1 STX in microSTX
(define-data-var verifier-count uint u0)
(define-data-var check-count uint u0)

;; Data Maps
(define-map verifiers principal
  {
    verified: bool,
    reputation-score: uint,
    checks-completed: uint,
    registration-block: uint
  }
)

(define-map background-checks uint
  {
    subject: principal,
    requester: principal,
    verifier: (optional principal),
    status: (string-ascii 20),
    check-type: (string-ascii 50),
    result-hash: (optional (buff 32)),
    requested-at: uint,
    completed-at: (optional uint),
    expiry-block: uint,
    fee-paid: uint
  }
)

(define-map subject-checks principal (list 50 uint))
(define-map requester-checks principal (list 50 uint))
(define-map verifier-assignments principal (list 50 uint))

(define-map check-permissions 
  {check-id: uint, viewer: principal}
  {granted: bool, granted-at: uint}
)

;; Read-only functions
(define-read-only (get-check-fee)
  (ok (var-get check-fee))
)

(define-read-only (get-verifier-info (verifier principal))
  (ok (map-get? verifiers verifier))
)

(define-read-only (get-background-check (check-id uint))
  (ok (map-get? background-checks check-id))
)

(define-read-only (get-subject-checks (subject principal))
  (ok (default-to (list) (map-get? subject-checks subject)))
)

(define-read-only (get-requester-checks (requester principal))
  (ok (default-to (list) (map-get? requester-checks requester)))
)

(define-read-only (has-permission (check-id uint) (viewer principal))
  (let ((check (unwrap! (map-get? background-checks check-id) (err err-not-found))))
    (ok (or 
      (is-eq viewer (get requester check))
      (is-eq viewer (get subject check))
      (is-eq (some viewer) (get verifier check))
      (default-to false (get granted (map-get? check-permissions {check-id: check-id, viewer: viewer})))
    ))
  )
)

;; Private functions
(define-private (add-to-list (item uint) (current-list (list 50 uint)))
  (unwrap-panic (as-max-len? (append current-list item) u50))
)

;; Public functions
(define-public (register-verifier)
  (let ((caller tx-sender))
    (asserts! (is-none (map-get? verifiers caller)) err-already-exists)
    (map-set verifiers caller {
      verified: false,
      reputation-score: u0,
      checks-completed: u0,
      registration-block: block-height
    })
    (var-set verifier-count (+ (var-get verifier-count) u1))
    (ok true)
  )
)

(define-public (approve-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (is-eq verifier contract-owner)) err-invalid-params)
    (let ((verifier-data (unwrap! (map-get? verifiers verifier) err-not-found)))
      (asserts! (not (get verified verifier-data)) err-already-exists)
      (map-set verifiers verifier (merge verifier-data {verified: true}))
      (ok true)
    )
  )
)

(define-public (request-background-check (subject principal) (check-type (string-ascii 50)))
  (let 
    (
      (check-id (+ (var-get check-count) u1))
      (fee (var-get check-fee))
    )
    (asserts! (> (len check-type) u0) err-invalid-params)
    (try! (stx-transfer? fee tx-sender (as-contract tx-sender)))
    (map-set background-checks check-id {
      subject: subject,
      requester: tx-sender,
      verifier: none,
      status: "pending",
      check-type: check-type,
      result-hash: none,
      requested-at: block-height,
      completed-at: none,
      expiry-block: (+ block-height u1440),
      fee-paid: fee
    })
    (map-set subject-checks subject 
      (add-to-list check-id (default-to (list) (map-get? subject-checks subject))))
    (map-set requester-checks tx-sender
      (add-to-list check-id (default-to (list) (map-get? requester-checks tx-sender))))
    (var-set check-count check-id)
    (ok check-id)
  )
)

(define-public (assign-verifier (check-id uint))
  (let 
    (
      (check (unwrap! (map-get? background-checks check-id) err-not-found))
      (verifier-data (unwrap! (map-get? verifiers tx-sender) err-not-found))
    )
    (asserts! (get verified verifier-data) err-unauthorized)
    (asserts! (is-eq (get status check) "pending") err-invalid-status)
    (asserts! (< block-height (get expiry-block check)) err-expired)
    (map-set background-checks check-id (merge check {
      verifier: (some tx-sender),
      status: "in-progress"
    }))
    (map-set verifier-assignments tx-sender
      (add-to-list check-id (default-to (list) (map-get? verifier-assignments tx-sender))))
    (ok true)
  )
)

(define-public (submit-check-result (check-id uint) (result-hash (buff 32)))
  (let 
    (
      (check (unwrap! (map-get? background-checks check-id) err-not-found))
      (verifier-data (unwrap! (map-get? verifiers tx-sender) err-not-found))
    )
    (asserts! (is-eq (some tx-sender) (get verifier check)) err-unauthorized)
    (asserts! (is-eq (get status check) "in-progress") err-invalid-status)
    (map-set background-checks check-id (merge check {
      status: "completed",
      result-hash: (some result-hash),
      completed-at: (some block-height)
    }))
    (map-set verifiers tx-sender (merge verifier-data {
      checks-completed: (+ (get checks-completed verifier-data) u1),
      reputation-score: (+ (get reputation-score verifier-data) u10)
    }))
    (try! (as-contract (stx-transfer? (get fee-paid check) tx-sender tx-sender)))
    (ok true)
  )
)

(define-public (grant-access (check-id uint) (viewer principal))
  (let ((check (unwrap! (map-get? background-checks check-id) err-not-found)))
    (asserts! (is-eq tx-sender (get subject check)) err-unauthorized)
    (map-set check-permissions {check-id: check-id, viewer: viewer}
      {granted: true, granted-at: block-height})
    (ok true)
  )
)

(define-public (revoke-access (check-id uint) (viewer principal))
  (let ((check (unwrap! (map-get? background-checks check-id) err-not-found)))
    (asserts! (is-eq tx-sender (get subject check)) err-unauthorized)
    (map-set check-permissions {check-id: check-id, viewer: viewer}
      {granted: false, granted-at: block-height})
    (ok true)
  )
)

(define-public (dispute-check (check-id uint))
  (let ((check (unwrap! (map-get? background-checks check-id) err-not-found)))
    (asserts! (or (is-eq tx-sender (get subject check)) 
                  (is-eq tx-sender (get requester check))) err-unauthorized)
    (asserts! (is-eq (get status check) "completed") err-invalid-status)
    (map-set background-checks check-id (merge check {status: "disputed"}))
    (ok true)
  )
)

(define-public (resolve-dispute (check-id uint) (resolution (string-ascii 20)))
  (let ((check (unwrap! (map-get? background-checks check-id) err-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status check) "disputed") err-invalid-status)
    (map-set background-checks check-id (merge check {status: resolution}))
    (ok true)
  )
)

(define-public (update-check-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-fee u0) err-invalid-params)
    (var-set check-fee new-fee)
    (ok true)
  )
)

(define-public (cancel-check (check-id uint))
  (let ((check (unwrap! (map-get? background-checks check-id) err-not-found)))
    (asserts! (is-eq tx-sender (get requester check)) err-unauthorized)
    (asserts! (is-eq (get status check) "pending") err-invalid-status)
    (map-set background-checks check-id (merge check {status: "cancelled"}))
    (try! (as-contract (stx-transfer? (get fee-paid check) tx-sender (get requester check))))
    (ok true)
  )
)