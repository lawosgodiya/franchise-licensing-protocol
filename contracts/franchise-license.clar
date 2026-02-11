;; Franchise Licensing Protocol
;; A smart contract system for managing retail franchise agreements on-chain

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-license-inactive (err u104))
(define-constant err-license-exists (err u105))
(define-constant err-territory-taken (err u106))
(define-constant err-insufficient-payment (err u107))
(define-constant err-compliance-low (err u108))
(define-constant err-already-initialized (err u109))
(define-constant err-not-initialized (err u110))
(define-constant err-invalid-status (err u111))
(define-constant err-payment-overdue (err u112))

;; License status codes
(define-constant status-pending u1)
(define-constant status-active u2)
(define-constant status-suspended u3)
(define-constant status-revoked u4)
(define-constant status-expired u5)

;; Data Variables
(define-data-var franchisor principal contract-owner)
(define-data-var franchisor-initialized bool false)
(define-data-var base-royalty-rate uint u500) ;; 5% in basis points
(define-data-var minimum-compliance-score uint u7000) ;; 70% minimum
(define-data-var license-counter uint u0)
(define-data-var territory-counter uint u0)
(define-data-var total-royalties-collected uint u0)
(define-data-var security-deposit-amount uint u10000000) ;; 10 STX in microSTX

;; Data Maps
(define-map franchise-licenses
  uint
  {
    franchisee: principal,
    territory-id: uint,
    issue-date: uint,
    expiry-date: uint,
    status: uint,
    royalty-rate: uint,
    total-paid: uint,
    last-payment: uint,
    next-payment-due: uint,
    security-deposit: uint,
    compliance-score: uint,
    revenue-reported: uint
  }
)

(define-map franchisee-to-license principal uint)

(define-map territory-registry
  uint
  {
    name: (string-ascii 50),
    latitude: int,
    longitude: int,
    radius: uint,
    occupied: bool,
    license-id: uint
  }
)

(define-map royalty-payments
  { license-id: uint, payment-id: uint }
  {
    amount: uint,
    timestamp: uint,
    period-start: uint,
    period-end: uint,
    revenue-basis: uint
  }
)

(define-map payment-counter uint uint)

(define-map compliance-reports
  { license-id: uint, report-id: uint }
  {
    score: uint,
    timestamp: uint,
    verified: bool,
    notes: (string-ascii 200)
  }
)

(define-map report-counter uint uint)

(define-map franchisor-balance principal uint)

;; Private Functions
(define-private (is-franchisor (caller principal))
  (is-eq caller (var-get franchisor))
)

(define-private (calculate-royalty (revenue uint) (rate uint))
  (/ (* revenue rate) u10000)
)

;; Public Functions - Administrative
(define-public (initialize-franchisor (brand-name (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (var-get franchisor-initialized)) err-already-initialized)
    (var-set franchisor tx-sender)
    (var-set franchisor-initialized true)
    (map-set franchisor-balance tx-sender u0)
    (ok true)
  )
)

(define-public (update-royalty-rate (new-rate uint))
  (begin
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (<= new-rate u10000) err-invalid-amount)
    (var-set base-royalty-rate new-rate)
    (ok true)
  )
)

(define-public (set-compliance-threshold (threshold uint))
  (begin
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (<= threshold u10000) err-invalid-amount)
    (var-set minimum-compliance-score threshold)
    (ok true)
  )
)

(define-public (update-security-deposit (amount uint))
  (begin
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (> amount u0) err-invalid-amount)
    (var-set security-deposit-amount amount)
    (ok true)
  )
)

;; Public Functions - Territory Management
(define-public (register-territory (name (string-ascii 50)) (lat int) (lon int) (radius uint))
  (let
    (
      (territory-id (+ (var-get territory-counter) u1))
    )
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (map-set territory-registry territory-id
      {
        name: name,
        latitude: lat,
        longitude: lon,
        radius: radius,
        occupied: false,
        license-id: u0
      }
    )
    (var-set territory-counter territory-id)
    (ok territory-id)
  )
)

;; Public Functions - License Operations
(define-public (issue-license (franchisee principal) (territory-id uint) (duration uint))
  (let
    (
      (license-id (+ (var-get license-counter) u1))
      (territory (unwrap! (map-get? territory-registry territory-id) err-not-found))
      (current-block stacks-block-height)
      (expiry (+ current-block duration))
    )
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (var-get franchisor-initialized) err-not-initialized)
    (asserts! (is-none (map-get? franchisee-to-license franchisee)) err-license-exists)
    (asserts! (not (get occupied territory)) err-territory-taken)
    
    (map-set franchise-licenses license-id
      {
        franchisee: franchisee,
        territory-id: territory-id,
        issue-date: current-block,
        expiry-date: expiry,
        status: status-pending,
        royalty-rate: (var-get base-royalty-rate),
        total-paid: u0,
        last-payment: u0,
        next-payment-due: (+ current-block u4320), ;; ~30 days in blocks
        security-deposit: u0,
        compliance-score: u10000,
        revenue-reported: u0
      }
    )
    
    (map-set territory-registry territory-id
      (merge territory { occupied: true, license-id: license-id })
    )
    
    (map-set franchisee-to-license franchisee license-id)
    (map-set payment-counter license-id u0)
    (map-set report-counter license-id u0)
    (var-set license-counter license-id)
    (ok license-id)
  )
)

(define-public (activate-license (license-id uint))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
      (deposit-amount (var-get security-deposit-amount))
    )
    (asserts! (is-eq tx-sender (get franchisee license)) err-unauthorized)
    (asserts! (is-eq (get status license) status-pending) err-invalid-status)
    
    (try! (stx-transfer? deposit-amount tx-sender (as-contract tx-sender)))
    
    (map-set franchise-licenses license-id
      (merge license {
        status: status-active,
        security-deposit: deposit-amount
      })
    )
    (ok true)
  )
)

(define-public (revoke-license (license-id uint))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
    )
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (not (is-eq (get status license) status-revoked)) err-invalid-status)
    
    (map-set franchise-licenses license-id
      (merge license { status: status-revoked })
    )
    (ok true)
  )
)

(define-public (suspend-license (license-id uint))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
    )
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (is-eq (get status license) status-active) err-invalid-status)
    
    (map-set franchise-licenses license-id
      (merge license { status: status-suspended })
    )
    (ok true)
  )
)

(define-public (reinstate-license (license-id uint))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
    )
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (is-eq (get status license) status-suspended) err-invalid-status)
    (asserts! (>= (get compliance-score license) (var-get minimum-compliance-score)) err-compliance-low)
    
    (map-set franchise-licenses license-id
      (merge license { status: status-active })
    )
    (ok true)
  )
)

(define-public (renew-license (license-id uint) (extension uint))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
      (new-expiry (+ (get expiry-date license) extension))
    )
    (asserts! (is-eq tx-sender (get franchisee license)) err-unauthorized)
    (asserts! (>= (get compliance-score license) (var-get minimum-compliance-score)) err-compliance-low)
    
    (map-set franchise-licenses license-id
      (merge license { expiry-date: new-expiry })
    )
    (ok true)
  )
)

(define-public (transfer-license (license-id uint) (new-franchisee principal))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
      (old-franchisee (get franchisee license))
    )
    (asserts! (is-eq tx-sender old-franchisee) err-unauthorized)
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (is-none (map-get? franchisee-to-license new-franchisee)) err-license-exists)
    (asserts! (is-eq (get status license) status-active) err-license-inactive)
    
    (map-delete franchisee-to-license old-franchisee)
    (map-set franchisee-to-license new-franchisee license-id)
    
    (map-set franchise-licenses license-id
      (merge license { franchisee: new-franchisee })
    )
    (ok true)
  )
)

;; Public Functions - Royalty Payments
(define-public (pay-royalty (license-id uint) (revenue uint) (period-start uint) (period-end uint))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
      (royalty-amount (calculate-royalty revenue (get royalty-rate license)))
      (payment-id (+ (default-to u0 (map-get? payment-counter license-id)) u1))
      (franchisor-addr (var-get franchisor))
      (current-balance (default-to u0 (map-get? franchisor-balance franchisor-addr)))
    )
    (asserts! (is-eq tx-sender (get franchisee license)) err-unauthorized)
    (asserts! (is-eq (get status license) status-active) err-license-inactive)
    (asserts! (> royalty-amount u0) err-invalid-amount)
    
    (try! (stx-transfer? royalty-amount tx-sender (as-contract tx-sender)))
    
    (map-set royalty-payments { license-id: license-id, payment-id: payment-id }
      {
        amount: royalty-amount,
        timestamp: stacks-block-height,
        period-start: period-start,
        period-end: period-end,
        revenue-basis: revenue
      }
    )
    
    (map-set franchise-licenses license-id
      (merge license {
        total-paid: (+ (get total-paid license) royalty-amount),
        last-payment: stacks-block-height,
        next-payment-due: (+ stacks-block-height u4320),
        revenue-reported: (+ (get revenue-reported license) revenue)
      })
    )
    
    (map-set payment-counter license-id payment-id)
    (map-set franchisor-balance franchisor-addr (+ current-balance royalty-amount))
    (var-set total-royalties-collected (+ (var-get total-royalties-collected) royalty-amount))
    (ok payment-id)
  )
)

(define-public (withdraw-royalties (amount uint))
  (let
    (
      (current-balance (default-to u0 (map-get? franchisor-balance tx-sender)))
    )
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (>= current-balance amount) err-insufficient-payment)
    
    (try! (as-contract (stx-transfer? amount tx-sender (var-get franchisor))))
    
    (map-set franchisor-balance tx-sender (- current-balance amount))
    (ok true)
  )
)

(define-public (refund-deposit (license-id uint))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
      (deposit (get security-deposit license))
      (franchisee (get franchisee license))
    )
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (or (is-eq (get status license) status-expired) (is-eq (get status license) status-revoked)) err-invalid-status)
    (asserts! (> deposit u0) err-invalid-amount)
    
    (try! (as-contract (stx-transfer? deposit tx-sender franchisee)))
    
    (map-set franchise-licenses license-id
      (merge license { security-deposit: u0 })
    )
    (ok true)
  )
)

;; Public Functions - Compliance
(define-public (submit-compliance-report (license-id uint) (score uint) (notes (string-ascii 200)))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
      (report-id (+ (default-to u0 (map-get? report-counter license-id)) u1))
    )
    (asserts! (is-eq tx-sender (get franchisee license)) err-unauthorized)
    (asserts! (is-eq (get status license) status-active) err-license-inactive)
    (asserts! (<= score u10000) err-invalid-amount)
    
    (map-set compliance-reports { license-id: license-id, report-id: report-id }
      {
        score: score,
        timestamp: stacks-block-height,
        verified: false,
        notes: notes
      }
    )
    
    (map-set report-counter license-id report-id)
    (ok report-id)
  )
)

(define-public (verify-compliance (license-id uint) (report-id uint) (verified-score uint))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
      (report (unwrap! (map-get? compliance-reports { license-id: license-id, report-id: report-id }) err-not-found))
    )
    (asserts! (is-franchisor tx-sender) err-owner-only)
    (asserts! (<= verified-score u10000) err-invalid-amount)
    
    (map-set compliance-reports { license-id: license-id, report-id: report-id }
      (merge report { verified: true, score: verified-score })
    )
    
    (map-set franchise-licenses license-id
      (merge license { compliance-score: verified-score })
    )
    
    (if (< verified-score (var-get minimum-compliance-score))
      (map-set franchise-licenses license-id
        (merge license { status: status-suspended, compliance-score: verified-score })
      )
      true
    )
    (ok true)
  )
)

;; Read-Only Functions
(define-read-only (get-license-details (license-id uint))
  (ok (map-get? franchise-licenses license-id))
)

(define-read-only (get-franchisee-license (franchisee principal))
  (ok (map-get? franchisee-to-license franchisee))
)

(define-read-only (get-territory-info (territory-id uint))
  (ok (map-get? territory-registry territory-id))
)

(define-read-only (get-royalty-payment (license-id uint) (payment-id uint))
  (ok (map-get? royalty-payments { license-id: license-id, payment-id: payment-id }))
)

(define-read-only (get-compliance-report (license-id uint) (report-id uint))
  (ok (map-get? compliance-reports { license-id: license-id, report-id: report-id }))
)

(define-read-only (get-franchisor-balance)
  (ok (map-get? franchisor-balance (var-get franchisor)))
)

(define-read-only (get-total-royalties)
  (ok (var-get total-royalties-collected))
)

(define-read-only (get-base-royalty-rate)
  (ok (var-get base-royalty-rate))
)

(define-read-only (get-minimum-compliance)
  (ok (var-get minimum-compliance-score))
)

(define-read-only (get-security-deposit-amount)
  (ok (var-get security-deposit-amount))
)

(define-read-only (check-payment-status (license-id uint))
  (let
    (
      (license (unwrap! (map-get? franchise-licenses license-id) err-not-found))
    )
    (ok {
      next-due: (get next-payment-due license),
      is-overdue: (> stacks-block-height (get next-payment-due license)),
      last-payment: (get last-payment license)
    })
  )
)

(define-read-only (get-license-count)
  (ok (var-get license-counter))
)

(define-read-only (get-territory-count)
  (ok (var-get territory-counter))
)

