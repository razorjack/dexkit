# frozen_string_literal: true

require "stripe"
require "twilio-ruby/security/request_validator"
require "with_advisory_lock"
require "dex/webhook/test_helpers"

# Only the host app belongs here. Each page supplies its own Dex classes and tests.
module RecipeApps
  class ApplicationRecord < ActiveRecord::Base
    self.abstract_class = true
  end

  module AssociationFilters
    class Customer < ApplicationRecord
    end

    class Order < ApplicationRecord
      belongs_to :customer
      has_many :line_items
    end

    class LineItem < ApplicationRecord
      belongs_to :order
    end
  end

  module CustomFullTextSearch
    class Product < ApplicationRecord
    end
  end

  module ExpressionColumns
    class Employee < ApplicationRecord
    end
  end

  module DateRanges
    class Shipment < ApplicationRecord
    end
  end

  module ValidationErrors
    class Employee < ApplicationRecord
      validates :name, presence: true, length: { maximum: 12 }
    end
  end

  module ComposingQueries
    class Customer
      extend MongoidHelpers

      _silence_mongoid_warnings { include Mongoid::Document }
      include Mongoid::Timestamps

      store_in collection: "recipe_customers_#{SecureRandom.hex(8)}"
      field :name, type: String
      field :email, type: String
      field :status, type: String
      field :tier, type: String
    end

    class Order
      extend MongoidHelpers

      _silence_mongoid_warnings { include Mongoid::Document }

      store_in collection: "recipe_orders_#{SecureRandom.hex(8)}"
      field :customer_id, type: BSON::ObjectId
      field :status, type: String
    end

    module Cleanup
      def after_teardown
        Customer.collection.drop
        Order.collection.drop
        super
      end
    end
  end

  module AdvisoryLock
    class Order
    end
  end

  module Rails
    def self.application = self

    def self.credentials
      ActiveSupport::OrderedOptions.new.merge(
        github_webhook_secret: "dexkit_recipe",
        shopify_webhook_secret: "dexkit_recipe",
        slack_signing_secret: "dexkit_recipe",
        stripe_webhook_secret: "whsec_dexkit_recipe",
        twilio_auth_token: "dexkit_recipe"
      )
    end
  end

  module Github
  end

  class Catalog
    class Sync < Dex::Operation
      prop :repo, String
    end
  end

  module Slack
  end

  module Shopify
  end

  class Order
    def self.find_by(stripe_charge_id:)
      new if stripe_charge_id == "ch_9"
    end

    def self.exists?(shopify_order_id:) = false

    class MarkPaid < Dex::Operation
      prop :order, Order
    end

    class Import < Dex::Operation
      prop :shopify_order_id, Integer
      prop :total, BigDecimal
      prop :customer_email, String
    end
  end

  class ShipmentNotification
    def self.find_by(twilio_sid:)
      new if twilio_sid == "SM2xIfd0f0899bd7d84dbb9dcb43c94e0c"
    end
  end

  class Shipment
    class ConfirmNotified < Dex::Operation
      prop :notification, ShipmentNotification
    end
  end
end
