;; invoice-authenticity-registry
;; Manages invoice verification, debtor tracking, fraud detection, and dispute resolution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-duplicate-invoice (err u105))
(define-constant err-invalid-amount (err u106))
(define-constant err-invalid-risk-score (err u107))

;; Data Variables
(define-data-var invoice-nonce uint u0)
(define-data-var debtor-nonce uint u0)

;; Invoice status types
(define-constant status-pending u1)
(define-constant status-verified u2)
(define-constant status-disputed u3)
(define-constant status-rejected u4)
(define-constant status-confirmed u5)

;; Data Maps
(define-map invoices
  { invoice-id: uint }
  {
    business: principal,
    debtor: principal,
    amount: uint,
    issue-date: uint,
    due-date: uint,
    status: uint,
    hash: (buff 32),
    created-at: uint,
    verified-at: (optional uint),
    verified-by: (optional principal)
  }
)

(define-map invoice-duplicates
  { hash: (buff 32) }
  { invoice-id: uint, registered-at: uint }
)

(define-map debtor-profiles
  { debtor: principal }
  {
    debtor-id: uint,
    total-invoices: uint,
    paid-on-time: uint,
    late-payments: uint,
    defaults: uint,
    total-volume: uint,
    risk-score: uint,
    last-updated: uint
  }
)

(define-map payment-history
  { debtor: principal, invoice-id: uint }
  {
    paid: bool,
    payment-date: (optional uint),
    days-late: uint,
    defaulted: bool
  }
)

(define-map disputes
  { invoice-id: uint }
  {
    raised-by: principal,
    reason: (string-ascii 256),
    raised-at: uint,
    resolved: bool,
    resolution: (optional (string-ascii 256)),
    resolved-at: (optional uint)
  }
)

(define-map business-invoices
  { business: principal, index: uint }
  { invoice-id: uint }
)

(define-map business-invoice-count
  { business: principal }
  { count: uint }
)

;; Read-only functions
(define-read-only (get-invoice (invoice-id uint))
  (map-get? invoices { invoice-id: invoice-id })
)

(define-read-only (get-debtor-profile (debtor principal))
  (map-get? debtor-profiles { debtor: debtor })
)

(define-read-only (get-payment-history (debtor principal) (invoice-id uint))
  (map-get? payment-history { debtor: debtor, invoice-id: invoice-id })
)

(define-read-only (get-dispute (invoice-id uint))
  (map-get? disputes { invoice-id: invoice-id })
)

(define-read-only (check-duplicate (hash (buff 32)))
  (map-get? invoice-duplicates { hash: hash })
)

(define-read-only (get-business-invoice-count (business principal))
  (default-to { count: u0 } (map-get? business-invoice-count { business: business }))
)

(define-read-only (get-business-invoice (business principal) (index uint))
  (map-get? business-invoices { business: business, index: index })
)

(define-read-only (calculate-risk-score (debtor principal))
  (let
    (
      (profile (unwrap! (get-debtor-profile debtor) u100))
      (total (get total-invoices profile))
      (on-time (get paid-on-time profile))
      (late (get late-payments profile))
      (defaults (get defaults profile))
    )
    (if (is-eq total u0)
      u50
      (let
        (
          (on-time-rate (/ (* on-time u100) total))
          (default-rate (/ (* defaults u100) total))
          (late-rate (/ (* late u100) total))
          (base-score (- u100 default-rate))
          (adjusted-score (- base-score (/ late-rate u2)))
        )
        (if (> adjusted-score u100) u100 adjusted-score)
      )
    )
  )
)

;; Public functions
(define-public (register-invoice
  (debtor principal)
  (amount uint)
  (issue-date uint)
  (due-date uint)
  (hash (buff 32))
)
  (let
    (
      (invoice-id (+ (var-get invoice-nonce) u1))
      (business tx-sender)
      (current-count (get count (get-business-invoice-count business)))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (is-none (check-duplicate hash)) err-duplicate-invoice)
    
    (map-set invoices
      { invoice-id: invoice-id }
      {
        business: business,
        debtor: debtor,
        amount: amount,
        issue-date: issue-date,
        due-date: due-date,
        status: status-pending,
        hash: hash,
        created-at: stacks-block-height,
        verified-at: none,
        verified-by: none
      }
    )
    
    (map-set invoice-duplicates { hash: hash } { invoice-id: invoice-id, registered-at: stacks-block-height })
    
    (map-set business-invoices
      { business: business, index: current-count }
      { invoice-id: invoice-id }
    )
    
    (map-set business-invoice-count
      { business: business }
      { count: (+ current-count u1) }
    )
    
    (var-set invoice-nonce invoice-id)
    (ok invoice-id)
  )
)

(define-public (verify-invoice (invoice-id uint))
  (let
    (
      (invoice (unwrap! (get-invoice invoice-id) err-not-found))
    )
    (asserts! (is-eq (get status invoice) status-pending) err-invalid-status)
    
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice {
        status: status-verified,
        verified-at: (some stacks-block-height),
        verified-by: (some tx-sender)
      })
    )
    (ok true)
  )
)

(define-public (confirm-by-debtor (invoice-id uint))
  (let
    (
      (invoice (unwrap! (get-invoice invoice-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get debtor invoice)) err-unauthorized)
    (asserts! (is-eq (get status invoice) status-verified) err-invalid-status)
    
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice { status: status-confirmed })
    )
    (ok true)
  )
)

(define-public (raise-dispute (invoice-id uint) (reason (string-ascii 256)))
  (let
    (
      (invoice (unwrap! (get-invoice invoice-id) err-not-found))
    )
    (asserts! (or (is-eq tx-sender (get business invoice)) (is-eq tx-sender (get debtor invoice))) err-unauthorized)
    
    (map-set disputes
      { invoice-id: invoice-id }
      {
        raised-by: tx-sender,
        reason: reason,
        raised-at: stacks-block-height,
        resolved: false,
        resolution: none,
        resolved-at: none
      }
    )
    
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice { status: status-disputed })
    )
    (ok true)
  )
)

(define-public (resolve-dispute (invoice-id uint) (resolution (string-ascii 256)) (approved bool))
  (let
    (
      (invoice (unwrap! (get-invoice invoice-id) err-not-found))
      (dispute (unwrap! (get-dispute invoice-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status invoice) status-disputed) err-invalid-status)
    
    (map-set disputes
      { invoice-id: invoice-id }
      (merge dispute {
        resolved: true,
        resolution: (some resolution),
        resolved-at: (some stacks-block-height)
      })
    )
    
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice { status: (if approved status-verified status-rejected) })
    )
    (ok true)
  )
)

(define-public (record-payment (debtor principal) (invoice-id uint) (paid-on-time bool) (days-late uint) (defaulted bool))
  (let
    (
      (invoice (unwrap! (get-invoice invoice-id) err-not-found))
      (profile-opt (get-debtor-profile debtor))
      (debtor-id (match profile-opt
        profile (get debtor-id profile)
        (begin
          (var-set debtor-nonce (+ (var-get debtor-nonce) u1))
          (var-get debtor-nonce)
        )
      ))
      (current-profile (default-to
        { debtor-id: debtor-id, total-invoices: u0, paid-on-time: u0, late-payments: u0, defaults: u0, total-volume: u0, risk-score: u50, last-updated: u0 }
        profile-opt
      ))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set payment-history
      { debtor: debtor, invoice-id: invoice-id }
      {
        paid: true,
        payment-date: (some stacks-block-height),
        days-late: days-late,
        defaulted: defaulted
      }
    )
    
    (let
      (
        (new-profile {
          debtor-id: debtor-id,
          total-invoices: (+ (get total-invoices current-profile) u1),
          paid-on-time: (if paid-on-time (+ (get paid-on-time current-profile) u1) (get paid-on-time current-profile)),
          late-payments: (if (and (not paid-on-time) (not defaulted)) (+ (get late-payments current-profile) u1) (get late-payments current-profile)),
          defaults: (if defaulted (+ (get defaults current-profile) u1) (get defaults current-profile)),
          total-volume: (+ (get total-volume current-profile) (get amount invoice)),
          risk-score: u0,
          last-updated: stacks-block-height
        })
      )
      (map-set debtor-profiles { debtor: debtor } new-profile)
      (let
        ((new-risk-score (calculate-risk-score debtor)))
        (map-set debtor-profiles
          { debtor: debtor }
          (merge new-profile { risk-score: new-risk-score })
        )
      )
    )
    (ok true)
  )
)

;; title: invoice-authenticity-registry
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

