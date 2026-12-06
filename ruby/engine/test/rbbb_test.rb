# frozen_string_literal: true

require_relative "test_helper"

class RBBBTest < Minitest::Test
  def test_exposes_compatibility_metadata
    assert_equal "0.2.0", RBBB::VERSION
    assert_equal "0.2.0-draft", RBBB::SPECIFICATION_VERSION
    assert_equal "pre-1.0", RBBB::RELEASE_STATUS
  end
end
