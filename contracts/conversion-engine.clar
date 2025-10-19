;; Conversion Engine Contract
;; Manages exchange rates between different loyalty currencies

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-CURRENCY-NOT-FOUND (err u301))
(define-constant ERR-INVALID-RATE (err u302))
(define-constant ERR-INSUFFICIENT-LIQUIDITY (err u303))
(define-constant ERR-CONVERSION-NOT-FOUND (err u304))
(define-constant ERR-INVALID-AMOUNT (err u305))
(define-constant ERR-RATE-EXPIRED (err u306))
(define-constant ERR-SLIPPAGE-EXCEEDED (err u307))

;; Currency Types
(define-constant UNIVERSAL-POINTS u1)
(define-constant AIRLINE-MILES u2)
(define-constant HOTEL-POINTS u3)
(define-constant CASHBACK-REWARDS u4)
(define-constant CREDIT-CARD-POINTS u5)
(define-constant RETAIL-POINTS u6)

;; Data Variables
(define-data-var currency-counter uint u0)
(define-data-var conversion-counter uint u0)
(define-data-var rate-update-counter uint u0)
(define-data-var base-conversion-rate uint u10000) ;; 1:1 default rate in basis points
(define-data-var max-slippage uint u500) ;; 5% max slippage

;; Data Maps
(define-map loyalty-currencies
  uint
  {
    name: (string-ascii 100),
    symbol: (string-ascii 10),
    issuer: principal,
    currency-type: uint,
    total-supply: uint,
    circulating-supply: uint,
    conversion-enabled: bool,
    min-conversion: uint,
    max-conversion: uint,
    liquidity-pool: uint,
    created-date: uint,
    active: bool
  }
)

(define-map conversion-rates
  { from-currency: uint, to-currency: uint }
  {
    rate: uint, ;; Conversion rate in basis points (10000 = 1:1)
    last-updated: uint,
    total-volume: uint,
    liquidity-from: uint,
    liquidity-to: uint,
    rate-setter: principal,
    valid-until: uint,
    spread: uint ;; Bid-ask spread in basis points
  }
)

(define-map point-conversions
  uint
  {
    customer: principal,
    from-currency: uint,
    to-currency: uint,
    amount-from: uint,
    amount-to: uint,
    conversion-rate: uint,
    timestamp: uint,
    fees-paid: uint,
    status: uint, ;; 1=pending, 2=completed, 3=failed, 4=cancelled
    expiry-date: uint
  }
)

(define-map currency-pairs
  { currency-a: uint, currency-b: uint }
  {
    pair-active: bool,
    daily-volume: uint,
    historical-high: uint,
    historical-low: uint,
    volatility: uint, ;; Volatility measure in basis points
    last-trade: uint
  }
)

(define-map user-balances
  { user: principal, currency: uint }
  uint ;; Balance amount
)

(define-map arbitrage-opportunities
  uint
  {
    currency-a: uint,
    currency-b: uint,
    currency-c: uint,
    profit-potential: uint, ;; In basis points
    detected-at: uint,
    expires-at: uint,
    exploited: bool
  }
)

(define-map liquidity-providers
  { provider: principal, currency: uint }
  {
    provided-amount: uint,
    rewards-earned: uint,
    last-provision: uint,
    active: bool
  }
)

(define-map rate-history
  uint ;; rate-update-counter
  {
    from-currency: uint,
    to-currency: uint,
    old-rate: uint,
    new-rate: uint,
    timestamp: uint,
    reason: (string-ascii 100)
  }
)

(define-map authorized-rate-setters
  principal
  bool
)

;; Private Functions
(define-private (is-authorized-rate-setter (setter principal))
  (default-to false (map-get? authorized-rate-setters setter))
)

(define-private (calculate-conversion-amount (amount uint) (rate uint) (fees uint))
  (let (
    (gross-amount (/ (* amount rate) u10000))
    (fee-amount (/ (* gross-amount fees) u10000))
  )
    (- gross-amount fee-amount)
  )
)

(define-private (calculate-slippage (expected uint) (actual uint))
  (if (> expected actual)
    (/ (* (- expected actual) u10000) expected)
    (/ (* (- actual expected) u10000) expected)
  )
)

(define-private (update-liquidity (from-currency uint) (to-currency uint) (amount-from uint) (amount-to uint))
  (let (
    (current-rate (default-to {
      rate: (var-get base-conversion-rate),
      last-updated: u0,
      total-volume: u0,
      liquidity-from: u0,
      liquidity-to: u0,
      rate-setter: CONTRACT-OWNER,
      valid-until: (+ burn-block-height u1440), ;; 10 days
      spread: u100
    } (map-get? conversion-rates { from-currency: from-currency, to-currency: to-currency })))
  )
    (map-set conversion-rates { from-currency: from-currency, to-currency: to-currency } (merge current-rate {
      total-volume: (+ (get total-volume current-rate) amount-from),
      liquidity-from: (- (get liquidity-from current-rate) amount-from),
      liquidity-to: (+ (get liquidity-to current-rate) amount-to),
      last-updated: burn-block-height
    }))
    true
  )
)

(define-private (detect-arbitrage-opportunity (currency-a uint) (currency-b uint) (currency-c uint))
  (let (
    (rate-ab (get-conversion-rate currency-a currency-b))
    (rate-bc (get-conversion-rate currency-b currency-c))
    (rate-ca (get-conversion-rate currency-c currency-a))
  )
    (if (and (is-some rate-ab) (is-some rate-bc) (is-some rate-ca))
      (let (
        (triangular-rate (/ (* (* (unwrap-panic rate-ab) (unwrap-panic rate-bc)) (unwrap-panic rate-ca)) (* u10000 u10000)))
        (profit (if (> triangular-rate u10000) (- triangular-rate u10000) u0))
      )
        (if (> profit u100) ;; Only record if profit > 1%
          (let ((arb-id (+ (var-get conversion-counter) u1)))
            (map-set arbitrage-opportunities arb-id {
              currency-a: currency-a,
              currency-b: currency-b,
              currency-c: currency-c,
              profit-potential: profit,
              detected-at: burn-block-height,
              expires-at: (+ burn-block-height u144), ;; 1 day
              exploited: false
            })
            (some arb-id)
          )
          none
        )
      )
      none
    )
  )
)

(define-private (get-conversion-rate (from-currency uint) (to-currency uint))
  (match (map-get? conversion-rates { from-currency: from-currency, to-currency: to-currency })
    rate-data
      (if (< burn-block-height (get valid-until rate-data))
        (some (get rate rate-data))
        none
      )
    none
  )
)

;; Public Functions

;; Register new loyalty currency
(define-public (register-currency
  (name (string-ascii 100))
  (symbol (string-ascii 10))
  (currency-type uint)
  (total-supply uint)
  (min-conversion uint)
  (max-conversion uint)
)
  (let (
    (currency-id (+ (var-get currency-counter) u1))
  )
    (asserts! (and (>= currency-type u1) (<= currency-type u6)) ERR-INVALID-RATE)
    (asserts! (> total-supply u0) ERR-INVALID-AMOUNT)
    (asserts! (> max-conversion min-conversion) ERR-INVALID-AMOUNT)
    
    (map-set loyalty-currencies currency-id {
      name: name,
      symbol: symbol,
      issuer: tx-sender,
      currency-type: currency-type,
      total-supply: total-supply,
      circulating-supply: u0,
      conversion-enabled: true,
      min-conversion: min-conversion,
      max-conversion: max-conversion,
      liquidity-pool: u0,
      created-date: burn-block-height,
      active: true
    })
    
    (var-set currency-counter currency-id)
    (ok currency-id)
  )
)

;; Set conversion rate between currencies
(define-public (set-conversion-rate
  (from-currency uint)
  (to-currency uint)
  (rate uint)
  (spread uint)
  (valid-duration uint)
)
  (begin
    (asserts! (is-authorized-rate-setter tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> rate u0) ERR-INVALID-RATE)
    (asserts! (<= spread u1000) ERR-INVALID-RATE) ;; Max 10% spread
    (asserts! (> valid-duration u0) ERR-INVALID-AMOUNT)
    
    ;; Record rate history
    (let (
      (old-rate (match (map-get? conversion-rates { from-currency: from-currency, to-currency: to-currency })
                  rate-data (get rate rate-data)
                  u0))
      (history-id (+ (var-get rate-update-counter) u1))
    )
      (map-set rate-history history-id {
        from-currency: from-currency,
        to-currency: to-currency,
        old-rate: old-rate,
        new-rate: rate,
        timestamp: burn-block-height,
        reason: "Manual rate update"
      })
      (var-set rate-update-counter history-id)
    )
    
    ;; Set new rate
    (map-set conversion-rates { from-currency: from-currency, to-currency: to-currency } {
      rate: rate,
      last-updated: burn-block-height,
      total-volume: u0,
      liquidity-from: u0,
      liquidity-to: u0,
      rate-setter: tx-sender,
      valid-until: (+ burn-block-height valid-duration),
      spread: spread
    })
    
    ;; Check for arbitrage opportunities
    (detect-arbitrage-opportunity from-currency to-currency UNIVERSAL-POINTS)
    
    (ok true)
  )
)

;; Convert points between currencies
(define-public (convert-points
  (from-currency uint)
  (to-currency uint)
  (amount uint)
  (max-slippage-tolerated uint)
)
  (let (
    (conversion-id (+ (var-get conversion-counter) u1))
    (rate-data (unwrap! (map-get? conversion-rates { from-currency: from-currency, to-currency: to-currency }) ERR-CURRENCY-NOT-FOUND))
    (current-rate (get rate rate-data))
    (spread (get spread rate-data))
    (fee-rate u50) ;; 0.5% conversion fee
  )
    (asserts! (< burn-block-height (get valid-until rate-data)) ERR-RATE-EXPIRED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= max-slippage-tolerated (var-get max-slippage)) ERR-SLIPPAGE-EXCEEDED)
    
    ;; Check currency limits
    (let (
      (from-currency-data (unwrap! (map-get? loyalty-currencies from-currency) ERR-CURRENCY-NOT-FOUND))
      (to-currency-data (unwrap! (map-get? loyalty-currencies to-currency) ERR-CURRENCY-NOT-FOUND))
    )
      (asserts! (get conversion-enabled from-currency-data) ERR-CURRENCY-NOT-FOUND)
      (asserts! (get conversion-enabled to-currency-data) ERR-CURRENCY-NOT-FOUND)
      (asserts! (>= amount (get min-conversion from-currency-data)) ERR-INVALID-AMOUNT)
      (asserts! (<= amount (get max-conversion from-currency-data)) ERR-INVALID-AMOUNT)
    )
    
    ;; Calculate conversion amount with fees
    (let (
      (expected-amount (calculate-conversion-amount amount current-rate fee-rate))
      (actual-rate (- current-rate spread)) ;; Apply spread
      (actual-amount (calculate-conversion-amount amount actual-rate fee-rate))
      (slippage (calculate-slippage expected-amount actual-amount))
    )
      (asserts! (<= slippage max-slippage-tolerated) ERR-SLIPPAGE-EXCEEDED)
      (asserts! (>= (get liquidity-to rate-data) actual-amount) ERR-INSUFFICIENT-LIQUIDITY)
      
      ;; Record conversion
      (map-set point-conversions conversion-id {
        customer: tx-sender,
        from-currency: from-currency,
        to-currency: to-currency,
        amount-from: amount,
        amount-to: actual-amount,
        conversion-rate: actual-rate,
        timestamp: burn-block-height,
        fees-paid: (/ (* actual-amount fee-rate) u10000),
        status: u2, ;; Completed
        expiry-date: (+ burn-block-height u1440) ;; 10 days
      })
      
      ;; Update liquidity
      (update-liquidity from-currency to-currency amount actual-amount)
      
      ;; Update user balances (conceptual - would integrate with actual balance tracking)
      (let (
        (from-balance (default-to u0 (map-get? user-balances { user: tx-sender, currency: from-currency })))
        (to-balance (default-to u0 (map-get? user-balances { user: tx-sender, currency: to-currency })))
      )
        (map-set user-balances { user: tx-sender, currency: from-currency } (- from-balance amount))
        (map-set user-balances { user: tx-sender, currency: to-currency } (+ to-balance actual-amount))
      )
      
      (var-set conversion-counter conversion-id)
      (ok { conversion-id: conversion-id, amount-received: actual-amount, fees-paid: (/ (* actual-amount fee-rate) u10000) })
    )
  )
)

;; Add liquidity to conversion pool
(define-public (add-liquidity
  (currency-a uint)
  (currency-b uint)
  (amount-a uint)
  (amount-b uint)
)
  (let (
    (rate-key { from-currency: currency-a, to-currency: currency-b })
    (current-rate (unwrap! (map-get? conversion-rates rate-key) ERR-CURRENCY-NOT-FOUND))
  )
    (asserts! (> amount-a u0) ERR-INVALID-AMOUNT)
    (asserts! (> amount-b u0) ERR-INVALID-AMOUNT)
    
    ;; Update liquidity pool
    (map-set conversion-rates rate-key (merge current-rate {
      liquidity-from: (+ (get liquidity-from current-rate) amount-a),
      liquidity-to: (+ (get liquidity-to current-rate) amount-b),
      last-updated: burn-block-height
    }))
    
    ;; Track liquidity provider
    (let (
      (provider-data-a (default-to {
        provided-amount: u0,
        rewards-earned: u0,
        last-provision: u0,
        active: true
      } (map-get? liquidity-providers { provider: tx-sender, currency: currency-a })))
      (provider-data-b (default-to {
        provided-amount: u0,
        rewards-earned: u0,
        last-provision: u0,
        active: true
      } (map-get? liquidity-providers { provider: tx-sender, currency: currency-b })))
    )
      (map-set liquidity-providers { provider: tx-sender, currency: currency-a } (merge provider-data-a {
        provided-amount: (+ (get provided-amount provider-data-a) amount-a),
        last-provision: burn-block-height
      }))
      (map-set liquidity-providers { provider: tx-sender, currency: currency-b } (merge provider-data-b {
        provided-amount: (+ (get provided-amount provider-data-b) amount-b),
        last-provision: burn-block-height
      }))
    )
    
    (ok true)
  )
)

;; Update currency settings (issuer only)
(define-public (update-currency-settings
  (currency-id uint)
  (conversion-enabled bool)
  (min-conversion uint)
  (max-conversion uint)
)
  (let (
    (currency-data (unwrap! (map-get? loyalty-currencies currency-id) ERR-CURRENCY-NOT-FOUND))
  )
    (asserts! (is-eq (get issuer currency-data) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> max-conversion min-conversion) ERR-INVALID-AMOUNT)
    
    (map-set loyalty-currencies currency-id (merge currency-data {
      conversion-enabled: conversion-enabled,
      min-conversion: min-conversion,
      max-conversion: max-conversion
    }))
    
    (ok true)
  )
)

;; Add authorized rate setter (owner only)
(define-public (add-rate-setter (setter principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set authorized-rate-setters setter true)
    (ok true)
  )
)

;; Remove authorized rate setter (owner only)
(define-public (remove-rate-setter (setter principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-delete authorized-rate-setters setter)
    (ok true)
  )
)

;; Read-only Functions

;; Get currency information
(define-read-only (get-currency (currency-id uint))
  (map-get? loyalty-currencies currency-id)
)

;; Get conversion rate
(define-read-only (get-rate (from-currency uint) (to-currency uint))
  (map-get? conversion-rates { from-currency: from-currency, to-currency: to-currency })
)

;; Get conversion details
(define-read-only (get-conversion (conversion-id uint))
  (map-get? point-conversions conversion-id)
)

;; Get user balance
(define-read-only (get-user-balance (user principal) (currency uint))
  (map-get? user-balances { user: user, currency: currency })
)

;; Get arbitrage opportunity
(define-read-only (get-arbitrage-opportunity (opportunity-id uint))
  (map-get? arbitrage-opportunities opportunity-id)
)

;; Get liquidity provider info
(define-read-only (get-liquidity-provider (provider principal) (currency uint))
  (map-get? liquidity-providers { provider: provider, currency: currency })
)

;; Get rate history
(define-read-only (get-rate-history (history-id uint))
  (map-get? rate-history history-id)
)

;; Calculate conversion preview
(define-read-only (preview-conversion
  (from-currency uint)
  (to-currency uint)
  (amount uint)
)
  (match (map-get? conversion-rates { from-currency: from-currency, to-currency: to-currency })
    rate-data
      (if (< burn-block-height (get valid-until rate-data))
        (let (
          (rate (get rate rate-data))
          (spread (get spread rate-data))
          (actual-rate (- rate spread))
          (fee-rate u50) ;; 0.5%
          (gross-amount (/ (* amount actual-rate) u10000))
          (fee-amount (/ (* gross-amount fee-rate) u10000))
        )
          (some {
            expected-amount: (- gross-amount fee-amount),
            fees: fee-amount,
            rate-used: actual-rate,
            expires-at: (get valid-until rate-data)
          })
        )
        none
      )
    none
  )
)

;; Check if rate setter is authorized
(define-read-only (is-rate-setter-authorized (setter principal))
  (is-authorized-rate-setter setter)
)

;; Get total statistics
(define-read-only (get-total-stats)
  {
    total-currencies: (var-get currency-counter),
    total-conversions: (var-get conversion-counter),
    rate-updates: (var-get rate-update-counter),
    base-rate: (var-get base-conversion-rate),
    max-slippage: (var-get max-slippage)
  }
)

;; title: conversion-engine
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

