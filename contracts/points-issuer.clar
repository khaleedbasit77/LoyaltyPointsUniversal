;; Points Issuer Contract
;; Issues loyalty points for qualifying purchases across partner merchants

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-MERCHANT-NOT-FOUND (err u101))
(define-constant ERR-CUSTOMER-NOT-FOUND (err u102))
(define-constant ERR-INVALID-AMOUNT (err u103))
(define-constant ERR-INVALID-RATE (err u104))
(define-constant ERR-MERCHANT-SUSPENDED (err u105))
(define-constant ERR-DAILY-LIMIT-EXCEEDED (err u106))
(define-constant ERR-INVALID-TIER (err u107))

;; Customer Tiers
(define-constant TIER-BRONZE u1)
(define-constant TIER-SILVER u2)
(define-constant TIER-GOLD u3)
(define-constant TIER-PLATINUM u4)

;; Merchant Categories
(define-constant CAT-GROCERY u1)
(define-constant CAT-FUEL u2)
(define-constant CAT-RESTAURANT u3)
(define-constant CAT-RETAIL u4)
(define-constant CAT-TRAVEL u5)
(define-constant CAT-UTILITIES u6)

;; Data Variables
(define-data-var merchant-counter uint u0)
(define-data-var transaction-counter uint u0)
(define-data-var total-points-issued uint u0)
(define-data-var daily-issue-limit uint u1000000) ;; 1M points per day limit
(define-data-var base-earning-rate uint u100) ;; 1.00% in basis points

;; Data Maps
(define-map merchants
  uint
  {
    owner: principal,
    name: (string-ascii 100),
    category: uint,
    base-rate: uint, ;; Points per STX spent (in basis points)
    bonus-rate: uint, ;; Additional bonus rate
    active: bool,
    suspended: bool,
    total-customers: uint,
    total-transactions: uint,
    total-points-issued: uint,
    registration-date: uint,
    last-activity: uint
  }
)

(define-map customer-accounts
  principal
  {
    tier: uint,
    total-points: uint,
    lifetime-earned: uint,
    total-spent: uint,
    tier-progress: uint,
    registration-date: uint,
    last-activity: uint,
    referral-count: uint,
    active: bool
  }
)

(define-map merchant-customers
  { merchant-id: uint, customer: principal }
  {
    first-purchase: uint,
    total-purchases: uint,
    total-spent: uint,
    points-earned: uint,
    last-purchase: uint,
    tier-at-merchant: uint
  }
)

(define-map point-transactions
  uint
  {
    customer: principal,
    merchant-id: uint,
    transaction-type: uint, ;; 1=earn, 2=bonus, 3=referral, 4=tier-upgrade
    points-amount: uint,
    purchase-amount: uint,
    earning-rate: uint,
    tier-multiplier: uint,
    timestamp: uint,
    transaction-hash: (optional (buff 32)),
    verified: bool
  }
)

(define-map tier-thresholds
  uint
  {
    min-spent: uint,
    earning-multiplier: uint, ;; Multiplier in basis points (10000 = 1.0x)
    bonus-categories: (list 6 uint)
  }
)

(define-map daily-issuance
  uint ;; day (block-height / 144)
  uint ;; total points issued
)

(define-map authorized-issuers
  principal
  bool
)

;; Private Functions
(define-private (is-authorized-issuer (issuer principal))
  (default-to false (map-get? authorized-issuers issuer))
)

(define-private (get-current-day)
  (/ burn-block-height u144)
)

(define-private (get-tier-multiplier (tier uint))
  (match (map-get? tier-thresholds tier)
    threshold-data (get earning-multiplier threshold-data)
    u10000 ;; Default 1.0x multiplier
  )
)

(define-private (calculate-tier-from-spent (total-spent uint))
  (if (>= total-spent u500000) ;; $5000
    TIER-PLATINUM
    (if (>= total-spent u200000) ;; $2000
      TIER-GOLD
      (if (>= total-spent u50000) ;; $500
        TIER-SILVER
        TIER-BRONZE
      )
    )
  )
)

(define-private (calculate-points-earned (amount uint) (base-rate uint) (tier-multiplier uint) (bonus-rate uint))
  (let (
    (base-points (/ (* amount base-rate) u10000))
    (tier-adjusted-points (/ (* base-points tier-multiplier) u10000))
    (bonus-points (/ (* amount bonus-rate) u10000))
  )
    (+ tier-adjusted-points bonus-points)
  )
)

(define-private (check-daily-limit (points-to-issue uint))
  (let (
    (current-day (get-current-day))
    (today-issued (default-to u0 (map-get? daily-issuance current-day)))
  )
    (<= (+ today-issued points-to-issue) (var-get daily-issue-limit))
  )
)

(define-private (update-daily-issuance (points uint))
  (let (
    (current-day (get-current-day))
    (today-issued (default-to u0 (map-get? daily-issuance current-day)))
  )
    (map-set daily-issuance current-day (+ today-issued points))
    true
  )
)

;; Public Functions

;; Register new merchant
(define-public (register-merchant
  (name (string-ascii 100))
  (category uint)
  (base-rate uint)
  (bonus-rate uint)
)
  (let (
    (merchant-id (+ (var-get merchant-counter) u1))
  )
    (asserts! (and (>= category u1) (<= category u6)) ERR-INVALID-RATE)
    (asserts! (<= base-rate u1000) ERR-INVALID-RATE) ;; Max 10% base rate
    (asserts! (<= bonus-rate u500) ERR-INVALID-RATE) ;; Max 5% bonus rate
    
    (map-set merchants merchant-id {
      owner: tx-sender,
      name: name,
      category: category,
      base-rate: base-rate,
      bonus-rate: bonus-rate,
      active: true,
      suspended: false,
      total-customers: u0,
      total-transactions: u0,
      total-points-issued: u0,
      registration-date: burn-block-height,
      last-activity: burn-block-height
    })
    
    (var-set merchant-counter merchant-id)
    (ok merchant-id)
  )
)

;; Register new customer
(define-public (register-customer)
  (begin
    (asserts! (is-none (map-get? customer-accounts tx-sender)) ERR-CUSTOMER-NOT-FOUND)
    
    (map-set customer-accounts tx-sender {
      tier: TIER-BRONZE,
      total-points: u0,
      lifetime-earned: u0,
      total-spent: u0,
      tier-progress: u0,
      registration-date: burn-block-height,
      last-activity: burn-block-height,
      referral-count: u0,
      active: true
    })
    
    (ok true)
  )
)

;; Issue points for purchase
(define-public (issue-points
  (customer principal)
  (merchant-id uint)
  (purchase-amount uint)
  (transaction-hash (optional (buff 32)))
)
  (let (
    (merchant-data (unwrap! (map-get? merchants merchant-id) ERR-MERCHANT-NOT-FOUND))
    (customer-data (unwrap! (map-get? customer-accounts customer) ERR-CUSTOMER-NOT-FOUND))
    (transaction-id (+ (var-get transaction-counter) u1))
    (tier-multiplier (get-tier-multiplier (get tier customer-data)))
    (points-earned (calculate-points-earned 
      purchase-amount 
      (get base-rate merchant-data)
      tier-multiplier
      (get bonus-rate merchant-data)))
  )
    (asserts! (is-eq (get owner merchant-data) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (get active merchant-data) ERR-MERCHANT-SUSPENDED)
    (asserts! (not (get suspended merchant-data)) ERR-MERCHANT-SUSPENDED)
    (asserts! (> purchase-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (check-daily-limit points-earned) ERR-DAILY-LIMIT-EXCEEDED)
    
    ;; Record transaction
    (map-set point-transactions transaction-id {
      customer: customer,
      merchant-id: merchant-id,
      transaction-type: u1, ;; Earn
      points-amount: points-earned,
      purchase-amount: purchase-amount,
      earning-rate: (get base-rate merchant-data),
      tier-multiplier: tier-multiplier,
      timestamp: burn-block-height,
      transaction-hash: transaction-hash,
      verified: true
    })
    
    ;; Update customer account
    (let (
      (new-total-points (+ (get total-points customer-data) points-earned))
      (new-total-spent (+ (get total-spent customer-data) purchase-amount))
      (new-tier (calculate-tier-from-spent new-total-spent))
    )
      (map-set customer-accounts customer (merge customer-data {
        tier: new-tier,
        total-points: new-total-points,
        lifetime-earned: (+ (get lifetime-earned customer-data) points-earned),
        total-spent: new-total-spent,
        last-activity: burn-block-height
      }))
    )
    
    ;; Update merchant-customer relationship
    (let (
      (relationship-data (default-to {
        first-purchase: burn-block-height,
        total-purchases: u0,
        total-spent: u0,
        points-earned: u0,
        last-purchase: u0,
        tier-at-merchant: TIER-BRONZE
      } (map-get? merchant-customers { merchant-id: merchant-id, customer: customer })))
    )
      (map-set merchant-customers { merchant-id: merchant-id, customer: customer } {
        first-purchase: (get first-purchase relationship-data),
        total-purchases: (+ (get total-purchases relationship-data) u1),
        total-spent: (+ (get total-spent relationship-data) purchase-amount),
        points-earned: (+ (get points-earned relationship-data) points-earned),
        last-purchase: burn-block-height,
        tier-at-merchant: (get tier customer-data)
      })
    )
    
    ;; Update merchant stats
    (map-set merchants merchant-id (merge merchant-data {
      total-transactions: (+ (get total-transactions merchant-data) u1),
      total-points-issued: (+ (get total-points-issued merchant-data) points-earned),
      last-activity: burn-block-height
    }))
    
    ;; Update global stats
    (var-set total-points-issued (+ (var-get total-points-issued) points-earned))
    (var-set transaction-counter transaction-id)
    (update-daily-issuance points-earned)
    
    (ok { transaction-id: transaction-id, points-earned: points-earned })
  )
)

;; Issue bonus points
(define-public (issue-bonus-points
  (customer principal)
  (merchant-id uint)
  (bonus-amount uint)
  (reason (string-ascii 100))
)
  (let (
    (merchant-data (unwrap! (map-get? merchants merchant-id) ERR-MERCHANT-NOT-FOUND))
    (customer-data (unwrap! (map-get? customer-accounts customer) ERR-CUSTOMER-NOT-FOUND))
    (transaction-id (+ (var-get transaction-counter) u1))
  )
    (asserts! (is-eq (get owner merchant-data) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> bonus-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (check-daily-limit bonus-amount) ERR-DAILY-LIMIT-EXCEEDED)
    
    ;; Record bonus transaction
    (map-set point-transactions transaction-id {
      customer: customer,
      merchant-id: merchant-id,
      transaction-type: u2, ;; Bonus
      points-amount: bonus-amount,
      purchase-amount: u0,
      earning-rate: u0,
      tier-multiplier: u10000,
      timestamp: burn-block-height,
      transaction-hash: none,
      verified: true
    })
    
    ;; Update customer points
    (map-set customer-accounts customer (merge customer-data {
      total-points: (+ (get total-points customer-data) bonus-amount),
      lifetime-earned: (+ (get lifetime-earned customer-data) bonus-amount),
      last-activity: burn-block-height
    }))
    
    ;; Update global stats
    (var-set total-points-issued (+ (var-get total-points-issued) bonus-amount))
    (var-set transaction-counter transaction-id)
    (update-daily-issuance bonus-amount)
    
    (ok transaction-id)
  )
)

;; Update merchant status
(define-public (update-merchant-status (merchant-id uint) (active bool) (suspended bool))
  (let (
    (merchant-data (unwrap! (map-get? merchants merchant-id) ERR-MERCHANT-NOT-FOUND))
  )
    (asserts! (or (is-eq (get owner merchant-data) tx-sender) (is-eq tx-sender CONTRACT-OWNER)) ERR-NOT-AUTHORIZED)
    
    (map-set merchants merchant-id (merge merchant-data {
      active: active,
      suspended: suspended
    }))
    
    (ok true)
  )
)

;; Set tier thresholds (owner only)
(define-public (set-tier-threshold
  (tier uint)
  (min-spent uint)
  (earning-multiplier uint)
  (bonus-categories (list 6 uint))
)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= tier u1) (<= tier u4)) ERR-INVALID-TIER)
    
    (map-set tier-thresholds tier {
      min-spent: min-spent,
      earning-multiplier: earning-multiplier,
      bonus-categories: bonus-categories
    })
    
    (ok true)
  )
)

;; Add authorized issuer (owner only)
(define-public (add-issuer (issuer principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set authorized-issuers issuer true)
    (ok true)
  )
)

;; Remove authorized issuer (owner only)
(define-public (remove-issuer (issuer principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-delete authorized-issuers issuer)
    (ok true)
  )
)

;; Read-only Functions

;; Get merchant information
(define-read-only (get-merchant (merchant-id uint))
  (map-get? merchants merchant-id)
)

;; Get customer account
(define-read-only (get-customer-account (customer principal))
  (map-get? customer-accounts customer)
)

;; Get merchant-customer relationship
(define-read-only (get-merchant-customer (merchant-id uint) (customer principal))
  (map-get? merchant-customers { merchant-id: merchant-id, customer: customer })
)

;; Get point transaction
(define-read-only (get-transaction (transaction-id uint))
  (map-get? point-transactions transaction-id)
)

;; Get tier threshold
(define-read-only (get-tier-threshold (tier uint))
  (map-get? tier-thresholds tier)
)

;; Get daily issuance
(define-read-only (get-daily-issuance (day uint))
  (map-get? daily-issuance day)
)

;; Get current day
(define-read-only (get-current-day-number)
  (get-current-day)
)

;; Check if issuer is authorized
(define-read-only (is-issuer-authorized (issuer principal))
  (is-authorized-issuer issuer)
)

;; Get total stats
(define-read-only (get-total-stats)
  {
    total-merchants: (var-get merchant-counter),
    total-transactions: (var-get transaction-counter),
    total-points-issued: (var-get total-points-issued),
    daily-limit: (var-get daily-issue-limit),
    base-rate: (var-get base-earning-rate)
  }
)

;; Calculate potential points for purchase
(define-read-only (calculate-potential-points
  (customer principal)
  (merchant-id uint)
  (purchase-amount uint)
)
  (match (map-get? merchants merchant-id)
    merchant-data
      (match (map-get? customer-accounts customer)
        customer-data
          (let (
            (tier-multiplier (get-tier-multiplier (get tier customer-data)))
            (points (calculate-points-earned 
              purchase-amount 
              (get base-rate merchant-data)
              tier-multiplier
              (get bonus-rate merchant-data)))
          )
            (some points)
          )
        none
      )
    none
  )
)

;; title: points-issuer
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

