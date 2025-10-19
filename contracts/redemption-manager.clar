;; Redemption Manager Contract
;; Handles point redemption across different reward catalogs

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-REWARD-NOT-FOUND (err u201))
(define-constant ERR-INSUFFICIENT-POINTS (err u202))
(define-constant ERR-REWARD-UNAVAILABLE (err u203))
(define-constant ERR-INVALID-AMOUNT (err u204))
(define-constant ERR-REDEMPTION-NOT-FOUND (err u205))
(define-constant ERR-PARTNER-NOT-FOUND (err u206))
(define-constant ERR-INVALID-CATEGORY (err u207))

;; Reward Categories
(define-constant CAT-MERCHANDISE u1)
(define-constant CAT-GIFT-CARDS u2)
(define-constant CAT-TRAVEL u3)
(define-constant CAT-CASHBACK u4)
(define-constant CAT-CHARITY u5)
(define-constant CAT-EXPERIENCES u6)

;; Redemption Status
(define-constant STATUS-PENDING u1)
(define-constant STATUS-PROCESSING u2)
(define-constant STATUS-SHIPPED u3)
(define-constant STATUS-DELIVERED u4)
(define-constant STATUS-CANCELLED u5)
(define-constant STATUS-EXPIRED u6)

;; Data Variables
(define-data-var reward-counter uint u0)
(define-data-var redemption-counter uint u0)
(define-data-var partner-counter uint u0)
(define-data-var total-redemptions uint u0)
(define-data-var total-points-redeemed uint u0)

;; Data Maps
(define-map reward-catalog
  uint
  {
    partner-id: uint,
    name: (string-ascii 100),
    description: (string-ascii 500),
    category: uint,
    points-cost: uint,
    cash-value: uint, ;; Equivalent cash value in micro-STX
    available-quantity: uint,
    total-redeemed: uint,
    active: bool,
    expiry-date: (optional uint),
    terms: (string-ascii 200),
    image-url: (optional (string-ascii 200))
  }
)

(define-map redemption-partners
  uint
  {
    owner: principal,
    name: (string-ascii 100),
    category: uint,
    contact-info: (string-ascii 200),
    fulfillment-time: uint, ;; Days to fulfill
    active: bool,
    suspended: bool,
    total-rewards: uint,
    total-redemptions: uint,
    rating: uint, ;; 1-5 star rating
    registration-date: uint
  }
)

(define-map point-redemptions
  uint
  {
    customer: principal,
    reward-id: uint,
    partner-id: uint,
    points-used: uint,
    cash-equivalent: uint,
    quantity: uint,
    status: uint,
    redemption-date: uint,
    processing-date: (optional uint),
    completion-date: (optional uint),
    tracking-info: (optional (string-ascii 100)),
    customer-notes: (optional (string-ascii 200)),
    fulfillment-address: (string-ascii 300)
  }
)

(define-map customer-redemption-history
  principal
  {
    total-redemptions: uint,
    total-points-redeemed: uint,
    favorite-category: uint,
    last-redemption: uint,
    average-redemption-value: uint
  }
)

(define-map partner-performance
  uint
  {
    avg-fulfillment-time: uint,
    success-rate: uint, ;; Percentage in basis points
    customer-satisfaction: uint, ;; 1-5 scale
    total-volume: uint,
    last-activity: uint
  }
)

(define-map reward-inventory
  uint ;; reward-id
  {
    reserved-quantity: uint,
    pending-fulfillment: uint,
    last-restock: uint,
    low-stock-threshold: uint,
    auto-restock: bool
  }
)

(define-map category-stats
  uint ;; category
  {
    total-rewards: uint,
    total-redemptions: uint,
    total-points-redeemed: uint,
    avg-points-per-redemption: uint,
    popularity-score: uint
  }
)

;; Private Functions
(define-private (is-authorized-partner (partner-id uint) (user principal))
  (match (map-get? redemption-partners partner-id)
    partner-data (is-eq (get owner partner-data) user)
    false
  )
)

(define-private (calculate-cash-equivalent (points uint) (conversion-rate uint))
  (/ (* points conversion-rate) u10000)
)

(define-private (update-customer-history (customer principal) (points uint) (category uint))
  (let (
    (history (default-to {
      total-redemptions: u0,
      total-points-redeemed: u0,
      favorite-category: category,
      last-redemption: u0,
      average-redemption-value: u0
    } (map-get? customer-redemption-history customer)))
    (new-total-redemptions (+ (get total-redemptions history) u1))
    (new-total-points (+ (get total-points-redeemed history) points))
  )
    (map-set customer-redemption-history customer {
      total-redemptions: new-total-redemptions,
      total-points-redeemed: new-total-points,
      favorite-category: category, ;; Simplified - could track most frequent
      last-redemption: burn-block-height,
      average-redemption-value: (if (> new-total-redemptions u0)
                                  (/ new-total-points new-total-redemptions)
                                  u0)
    })
    true
  )
)

(define-private (update-category-stats (category uint) (points uint))
  (let (
    (stats (default-to {
      total-rewards: u0,
      total-redemptions: u0,
      total-points-redeemed: u0,
      avg-points-per-redemption: u0,
      popularity-score: u0
    } (map-get? category-stats category)))
    (new-redemptions (+ (get total-redemptions stats) u1))
    (new-points-total (+ (get total-points-redeemed stats) points))
  )
    (map-set category-stats category {
      total-rewards: (get total-rewards stats),
      total-redemptions: new-redemptions,
      total-points-redeemed: new-points-total,
      avg-points-per-redemption: (if (> new-redemptions u0)
                                   (/ new-points-total new-redemptions)
                                   u0),
      popularity-score: (+ (get popularity-score stats) u1)
    })
    true
  )
)

(define-private (check-inventory-availability (reward-id uint) (quantity uint))
  (match (map-get? reward-catalog reward-id)
    reward-data
      (let (
        (available (get available-quantity reward-data))
        (inventory (default-to {
          reserved-quantity: u0,
          pending-fulfillment: u0,
          last-restock: u0,
          low-stock-threshold: u10,
          auto-restock: false
        } (map-get? reward-inventory reward-id)))
      )
        (>= (- available (get reserved-quantity inventory)) quantity)
      )
    false
  )
)

;; Public Functions

;; Register redemption partner
(define-public (register-partner
  (name (string-ascii 100))
  (category uint)
  (contact-info (string-ascii 200))
  (fulfillment-time uint)
)
  (let (
    (partner-id (+ (var-get partner-counter) u1))
  )
    (asserts! (and (>= category u1) (<= category u6)) ERR-INVALID-CATEGORY)
    (asserts! (> fulfillment-time u0) ERR-INVALID-AMOUNT)
    
    (map-set redemption-partners partner-id {
      owner: tx-sender,
      name: name,
      category: category,
      contact-info: contact-info,
      fulfillment-time: fulfillment-time,
      active: true,
      suspended: false,
      total-rewards: u0,
      total-redemptions: u0,
      rating: u5, ;; Start with 5 stars
      registration-date: burn-block-height
    })
    
    (var-set partner-counter partner-id)
    (ok partner-id)
  )
)

;; Add reward to catalog
(define-public (add-reward
  (partner-id uint)
  (name (string-ascii 100))
  (description (string-ascii 500))
  (category uint)
  (points-cost uint)
  (cash-value uint)
  (available-quantity uint)
  (expiry-date (optional uint))
  (terms (string-ascii 200))
  (image-url (optional (string-ascii 200)))
)
  (let (
    (reward-id (+ (var-get reward-counter) u1))
    (partner-data (unwrap! (map-get? redemption-partners partner-id) ERR-PARTNER-NOT-FOUND))
  )
    (asserts! (is-authorized-partner partner-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (get active partner-data) ERR-PARTNER-NOT-FOUND)
    (asserts! (and (>= category u1) (<= category u6)) ERR-INVALID-CATEGORY)
    (asserts! (> points-cost u0) ERR-INVALID-AMOUNT)
    (asserts! (> available-quantity u0) ERR-INVALID-AMOUNT)
    
    (map-set reward-catalog reward-id {
      partner-id: partner-id,
      name: name,
      description: description,
      category: category,
      points-cost: points-cost,
      cash-value: cash-value,
      available-quantity: available-quantity,
      total-redeemed: u0,
      active: true,
      expiry-date: expiry-date,
      terms: terms,
      image-url: image-url
    })
    
    ;; Initialize inventory tracking
    (map-set reward-inventory reward-id {
      reserved-quantity: u0,
      pending-fulfillment: u0,
      last-restock: burn-block-height,
      low-stock-threshold: (/ available-quantity u10), ;; 10% threshold
      auto-restock: false
    })
    
    ;; Update partner stats
    (map-set redemption-partners partner-id (merge partner-data {
      total-rewards: (+ (get total-rewards partner-data) u1)
    }))
    
    (var-set reward-counter reward-id)
    (ok reward-id)
  )
)

;; Redeem points for reward
(define-public (redeem-points
  (reward-id uint)
  (quantity uint)
  (fulfillment-address (string-ascii 300))
  (customer-notes (optional (string-ascii 200)))
)
  (let (
    (reward-data (unwrap! (map-get? reward-catalog reward-id) ERR-REWARD-NOT-FOUND))
    (redemption-id (+ (var-get redemption-counter) u1))
    (total-points-needed (* (get points-cost reward-data) quantity))
    (total-cash-equivalent (* (get cash-value reward-data) quantity))
  )
    (asserts! (get active reward-data) ERR-REWARD-UNAVAILABLE)
    (asserts! (> quantity u0) ERR-INVALID-AMOUNT)
    (asserts! (check-inventory-availability reward-id quantity) ERR-REWARD-UNAVAILABLE)
    
    ;; Check if customer has enough points (would integrate with points-issuer)
    ;; For now, we assume points are available
    
    ;; Reserve inventory
    (let (
      (inventory (unwrap! (map-get? reward-inventory reward-id) ERR-REWARD-NOT-FOUND))
    )
      (map-set reward-inventory reward-id (merge inventory {
        reserved-quantity: (+ (get reserved-quantity inventory) quantity),
        pending-fulfillment: (+ (get pending-fulfillment inventory) quantity)
      }))
    )
    
    ;; Create redemption record
    (map-set point-redemptions redemption-id {
      customer: tx-sender,
      reward-id: reward-id,
      partner-id: (get partner-id reward-data),
      points-used: total-points-needed,
      cash-equivalent: total-cash-equivalent,
      quantity: quantity,
      status: STATUS-PENDING,
      redemption-date: burn-block-height,
      processing-date: none,
      completion-date: none,
      tracking-info: none,
      customer-notes: customer-notes,
      fulfillment-address: fulfillment-address
    })
    
    ;; Update statistics
    (update-customer-history tx-sender total-points-needed (get category reward-data))
    (update-category-stats (get category reward-data) total-points-needed)
    
    ;; Update global counters
    (var-set total-redemptions (+ (var-get total-redemptions) u1))
    (var-set total-points-redeemed (+ (var-get total-points-redeemed) total-points-needed))
    (var-set redemption-counter redemption-id)
    
    (ok redemption-id)
  )
)

;; Update redemption status (partner only)
(define-public (update-redemption-status
  (redemption-id uint)
  (new-status uint)
  (tracking-info (optional (string-ascii 100)))
)
  (let (
    (redemption-data (unwrap! (map-get? point-redemptions redemption-id) ERR-REDEMPTION-NOT-FOUND))
  )
    (asserts! (is-authorized-partner (get partner-id redemption-data) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= new-status u1) (<= new-status u6)) ERR-INVALID-AMOUNT)
    
    (map-set point-redemptions redemption-id (merge redemption-data {
      status: new-status,
      processing-date: (if (is-eq new-status STATUS-PROCESSING) (some burn-block-height) (get processing-date redemption-data)),
      completion-date: (if (or (is-eq new-status STATUS-DELIVERED) (is-eq new-status STATUS-CANCELLED))
                        (some burn-block-height)
                        (get completion-date redemption-data)),
      tracking-info: tracking-info
    }))
    
    ;; Update inventory if cancelled
    (if (is-eq new-status STATUS-CANCELLED)
      (let (
        (inventory (unwrap! (map-get? reward-inventory (get reward-id redemption-data)) ERR-REWARD-NOT-FOUND))
      )
        (map-set reward-inventory (get reward-id redemption-data) (merge inventory {
          reserved-quantity: (- (get reserved-quantity inventory) (get quantity redemption-data)),
          pending-fulfillment: (- (get pending-fulfillment inventory) (get quantity redemption-data))
        }))
      )
      true
    )
    
    (ok true)
  )
)

;; Update reward availability
(define-public (update-reward-inventory
  (reward-id uint)
  (new-quantity uint)
  (active bool)
)
  (let (
    (reward-data (unwrap! (map-get? reward-catalog reward-id) ERR-REWARD-NOT-FOUND))
  )
    (asserts! (is-authorized-partner (get partner-id reward-data) tx-sender) ERR-NOT-AUTHORIZED)
    
    (map-set reward-catalog reward-id (merge reward-data {
      available-quantity: new-quantity,
      active: active
    }))
    
    ;; Update inventory tracking
    (let (
      (inventory (unwrap! (map-get? reward-inventory reward-id) ERR-REWARD-NOT-FOUND))
    )
      (map-set reward-inventory reward-id (merge inventory {
        last-restock: burn-block-height
      }))
    )
    
    (ok true)
  )
)

;; Cancel redemption (customer only, if still pending)
(define-public (cancel-redemption (redemption-id uint))
  (let (
    (redemption-data (unwrap! (map-get? point-redemptions redemption-id) ERR-REDEMPTION-NOT-FOUND))
  )
    (asserts! (is-eq (get customer redemption-data) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status redemption-data) STATUS-PENDING) ERR-NOT-AUTHORIZED)
    
    ;; Update redemption status
    (map-set point-redemptions redemption-id (merge redemption-data {
      status: STATUS-CANCELLED,
      completion-date: (some burn-block-height)
    }))
    
    ;; Return reserved inventory
    (let (
      (inventory (unwrap! (map-get? reward-inventory (get reward-id redemption-data)) ERR-REWARD-NOT-FOUND))
    )
      (map-set reward-inventory (get reward-id redemption-data) (merge inventory {
        reserved-quantity: (- (get reserved-quantity inventory) (get quantity redemption-data)),
        pending-fulfillment: (- (get pending-fulfillment inventory) (get quantity redemption-data))
      }))
    )
    
    (ok true)
  )
)

;; Read-only Functions

;; Get reward details
(define-read-only (get-reward (reward-id uint))
  (map-get? reward-catalog reward-id)
)

;; Get redemption partner
(define-read-only (get-partner (partner-id uint))
  (map-get? redemption-partners partner-id)
)

;; Get redemption details
(define-read-only (get-redemption (redemption-id uint))
  (map-get? point-redemptions redemption-id)
)

;; Get customer redemption history
(define-read-only (get-customer-history (customer principal))
  (map-get? customer-redemption-history customer)
)

;; Get partner performance
(define-read-only (get-partner-performance (partner-id uint))
  (map-get? partner-performance partner-id)
)

;; Get reward inventory
(define-read-only (get-reward-inventory (reward-id uint))
  (map-get? reward-inventory reward-id)
)

;; Get category statistics
(define-read-only (get-category-stats (category uint))
  (map-get? category-stats category)
)

;; Get total statistics
(define-read-only (get-total-stats)
  {
    total-partners: (var-get partner-counter),
    total-rewards: (var-get reward-counter),
    total-redemptions: (var-get total-redemptions),
    total-points-redeemed: (var-get total-points-redeemed)
  }
)

;; Check reward availability
(define-read-only (check-reward-availability (reward-id uint) (quantity uint))
  (check-inventory-availability reward-id quantity)
)

;; Calculate redemption cost
(define-read-only (calculate-redemption-cost (reward-id uint) (quantity uint))
  (match (map-get? reward-catalog reward-id)
    reward-data 
      (some {
        total-points: (* (get points-cost reward-data) quantity),
        cash-equivalent: (* (get cash-value reward-data) quantity),
        available: (check-inventory-availability reward-id quantity)
      })
    none
  )
)

;; title: redemption-manager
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

