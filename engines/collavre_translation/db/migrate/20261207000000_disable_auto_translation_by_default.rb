class DisableAutoTranslationByDefault < ActiveRecord::Migration[8.0]
  def change
    change_column_default :users, :auto_translation_enabled, from: true, to: false
  end
end
