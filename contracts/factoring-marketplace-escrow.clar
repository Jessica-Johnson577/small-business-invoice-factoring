;; factoring-marketplace-escrow
;; Facilitates invoice sales, escrow management, payment collection, and investor portfolio tracking

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-amount (err u203))
(define-constant err-insufficient-funds (err u204))
(define-constant err-already-sold (err u205))
(define-constant err-not-for-sale (err u206))
(define-constant err-invalid-status (err u207))
(define-constant err-payment-failed (err u208))
(define-constant err-already-collected (err u209))

;; Data Variables
(define-data-var listing-nonce uint u0)
(define-data-var escrow-nonce uint u0)

;; Listing status types
(define-constant listing-active u1)
(define-constant listing-sold u2)
(define-constant listing-cancelled u3)

;; Payment status types
(define-constant payment-pending u1)
(define-constant payment-collected u2)
(define-constant payment-late u3)
(define-constant payment-defaulted u4)

;; Data Maps
(define-map listings
  { listing-id: uint }
  {
    invoice-id: uint,
    seller: principal,
    amount: uint,
    discount-rate: uint,
    asking-price: uint,
    status: uint,
    listed-at: uint,
    expires-at: uint
  }
)

(define-map sales
  { listing-id: uint }
  {
    buyer: principal,
    purchase-price: uint,
    purchased-at: uint,
    invoice-amount: uint,
    expected-return: uint
  }
)

(define-map escrow-accounts
  { escrow-id: uint }
  {
    listing-id: uint,
    buyer: principal,
    seller: principal,
    amount: uint,
    released: bool,
    created-at: uint
  }
)

(define-map payment-collections
  { listing-id: uint }
  {
    collected: bool,
    collection-date: (optional uint),
    amount-collected: uint,
    payment-status: uint,
    days-overdue: uint
  }
)

(define-map investor-portfolios
  { investor: principal, index: uint }
  { listing-id: uint }
)

(define-map investor-stats
  { investor: principal }
  {
    total-investments: uint,
    total-invested: uint,
    total-returns: uint,
    active-investments: uint,
    completed-investments: uint,
    defaulted-investments: uint
  }
)

(define-map seller-stats
  { seller: principal }
  {
    total-listings: uint,
    total-sold: uint,
    total-raised: uint,
    active-listings: uint
  }
)

(define-map listing-by-invoice
  { invoice-id: uint }
  { listing-id: uint }
)

;; Read-only functions
(define-read-only (get-listing (listing-id uint))
  (map-get? listings { listing-id: listing-id })
)

(define-read-only (get-sale (listing-id uint))
  (map-get? sales { listing-id: listing-id })
)

(define-read-only (get-escrow (escrow-id uint))
  (map-get? escrow-accounts { escrow-id: escrow-id })
)

(define-read-only (get-payment-collection (listing-id uint))
  (map-get? payment-collections { listing-id: listing-id })
)

(define-read-only (get-investor-stats (investor principal))
  (default-to
    { total-investments: u0, total-invested: u0, total-returns: u0, active-investments: u0, completed-investments: u0, defaulted-investments: u0 }
    (map-get? investor-stats { investor: investor })
  )
)

(define-read-only (get-seller-stats (seller principal))
  (default-to
    { total-listings: u0, total-sold: u0, total-raised: u0, active-listings: u0 }
    (map-get? seller-stats { seller: seller })
  )
)

(define-read-only (get-listing-by-invoice (invoice-id uint))
  (map-get? listing-by-invoice { invoice-id: invoice-id })
)

(define-read-only (get-investor-portfolio (investor principal) (index uint))
  (map-get? investor-portfolios { investor: investor, index: index })
)

(define-read-only (calculate-expected-return (purchase-price uint) (invoice-amount uint))
  (- invoice-amount purchase-price)
)

(define-read-only (calculate-return-rate (purchase-price uint) (invoice-amount uint))
  (if (> purchase-price u0)
    (/ (* (- invoice-amount purchase-price) u10000) purchase-price)
    u0
  )
)

;; Public functions
(define-public (list-invoice
  (invoice-id uint)
  (amount uint)
  (discount-rate uint)
  (duration uint)
)
  (let
    (
      (listing-id (+ (var-get listing-nonce) u1))
      (asking-price (- amount (/ (* amount discount-rate) u10000)))
      (seller-stat (get-seller-stats tx-sender))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (< discount-rate u10000) err-invalid-amount)
    
    (map-set listings
      { listing-id: listing-id }
      {
        invoice-id: invoice-id,
        seller: tx-sender,
        amount: amount,
        discount-rate: discount-rate,
        asking-price: asking-price,
        status: listing-active,
        listed-at: stacks-block-height,
        expires-at: (+ stacks-block-height duration)
      }
    )
    
    (map-set listing-by-invoice { invoice-id: invoice-id } { listing-id: listing-id })
    
    (map-set seller-stats
      { seller: tx-sender }
      {
        total-listings: (+ (get total-listings seller-stat) u1),
        total-sold: (get total-sold seller-stat),
        total-raised: (get total-raised seller-stat),
        active-listings: (+ (get active-listings seller-stat) u1)
      }
    )
    
    (var-set listing-nonce listing-id)
    (ok listing-id)
  )
)

(define-public (purchase-invoice (listing-id uint))
  (let
    (
      (listing (unwrap! (get-listing listing-id) err-not-found))
      (escrow-id (+ (var-get escrow-nonce) u1))
      (asking-price (get asking-price listing))
      (seller (get seller listing))
      (investor-stat (get-investor-stats tx-sender))
      (seller-stat (get-seller-stats seller))
    )
    (asserts! (is-eq (get status listing) listing-active) err-not-for-sale)
    (asserts! (< stacks-block-height (get expires-at listing)) err-not-for-sale)
    
    (try! (stx-transfer? asking-price tx-sender (as-contract tx-sender)))
    
    (map-set listings
      { listing-id: listing-id }
      (merge listing { status: listing-sold })
    )
    
    (map-set sales
      { listing-id: listing-id }
      {
        buyer: tx-sender,
        purchase-price: asking-price,
        purchased-at: stacks-block-height,
        invoice-amount: (get amount listing),
        expected-return: (calculate-expected-return asking-price (get amount listing))
      }
    )
    
    (map-set escrow-accounts
      { escrow-id: escrow-id }
      {
        listing-id: listing-id,
        buyer: tx-sender,
        seller: seller,
        amount: asking-price,
        released: false,
        created-at: stacks-block-height
      }
    )
    
    (map-set investor-stats
      { investor: tx-sender }
      {
        total-investments: (+ (get total-investments investor-stat) u1),
        total-invested: (+ (get total-invested investor-stat) asking-price),
        total-returns: (get total-returns investor-stat),
        active-investments: (+ (get active-investments investor-stat) u1),
        completed-investments: (get completed-investments investor-stat),
        defaulted-investments: (get defaulted-investments investor-stat)
      }
    )
    
    (map-set investor-portfolios
      { investor: tx-sender, index: (get total-investments investor-stat) }
      { listing-id: listing-id }
    )
    
    (map-set seller-stats
      { seller: seller }
      {
        total-listings: (get total-listings seller-stat),
        total-sold: (+ (get total-sold seller-stat) u1),
        total-raised: (+ (get total-raised seller-stat) asking-price),
        active-listings: (- (get active-listings seller-stat) u1)
      }
    )
    
    (var-set escrow-nonce escrow-id)
    (ok escrow-id)
  )
)

(define-public (release-escrow-to-seller (escrow-id uint))
  (let
    (
      (escrow (unwrap! (get-escrow escrow-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get released escrow)) err-already-collected)
    
    (try! (as-contract (stx-transfer? (get amount escrow) tx-sender (get seller escrow))))
    
    (map-set escrow-accounts
      { escrow-id: escrow-id }
      (merge escrow { released: true })
    )
    (ok true)
  )
)

(define-public (collect-payment (listing-id uint) (amount-collected uint) (on-time bool) (days-overdue uint))
  (let
    (
      (listing (unwrap! (get-listing listing-id) err-not-found))
      (sale (unwrap! (get-sale listing-id) err-not-found))
      (buyer (get buyer sale))
      (investor-stat (get-investor-stats buyer))
      (status (if on-time payment-collected
                (if (> days-overdue u0) payment-late payment-defaulted)))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (get-payment-collection listing-id)) err-already-collected)
    
    (map-set payment-collections
      { listing-id: listing-id }
      {
        collected: true,
        collection-date: (some stacks-block-height),
        amount-collected: amount-collected,
        payment-status: status,
        days-overdue: days-overdue
      }
    )
    
    (if (> amount-collected u0)
      (try! (as-contract (stx-transfer? amount-collected tx-sender buyer)))
      true
    )
    
    (map-set investor-stats
      { investor: buyer }
      {
        total-investments: (get total-investments investor-stat),
        total-invested: (get total-invested investor-stat),
        total-returns: (+ (get total-returns investor-stat) amount-collected),
        active-investments: (- (get active-investments investor-stat) u1),
        completed-investments: (if (is-eq status payment-defaulted)
          (get completed-investments investor-stat)
          (+ (get completed-investments investor-stat) u1)
        ),
        defaulted-investments: (if (is-eq status payment-defaulted)
          (+ (get defaulted-investments investor-stat) u1)
          (get defaulted-investments investor-stat)
        )
      }
    )
    (ok true)
  )
)

(define-public (cancel-listing (listing-id uint))
  (let
    (
      (listing (unwrap! (get-listing listing-id) err-not-found))
      (seller-stat (get-seller-stats tx-sender))
    )
    (asserts! (is-eq tx-sender (get seller listing)) err-unauthorized)
    (asserts! (is-eq (get status listing) listing-active) err-invalid-status)
    (asserts! (is-none (get-sale listing-id)) err-already-sold)
    
    (map-set listings
      { listing-id: listing-id }
      (merge listing { status: listing-cancelled })
    )
    
    (map-set seller-stats
      { seller: tx-sender }
      (merge seller-stat { active-listings: (- (get active-listings seller-stat) u1) })
    )
    (ok true)
  )
)

(define-public (mark-payment-late (listing-id uint) (days-overdue uint))
  (let
    (
      (collection (unwrap! (get-payment-collection listing-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set payment-collections
      { listing-id: listing-id }
      (merge collection {
        payment-status: payment-late,
        days-overdue: days-overdue
      })
    )
    (ok true)
  )
)

(define-public (mark-payment-defaulted (listing-id uint))
  (let
    (
      (collection (unwrap! (get-payment-collection listing-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set payment-collections
      { listing-id: listing-id }
      (merge collection { payment-status: payment-defaulted })
    )
    (ok true)
  )
)

;; title: factoring-marketplace-escrow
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

