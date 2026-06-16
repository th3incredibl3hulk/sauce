# frozen_string_literal: true

class SourceDocumentPolicy < ApplicationPolicy
  def upload_documents?
    true
  end
end
