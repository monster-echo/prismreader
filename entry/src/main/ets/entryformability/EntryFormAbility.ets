import { Want } from '@kit.AbilityKit';
import { formBindingData, FormExtensionAbility, formInfo } from '@kit.FormKit';
import { ReadingCard } from '../services/ReadingCard';

export default class EntryFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const id = want.parameters ? want.parameters[formInfo.FormParam.IDENTITY_KEY] : undefined;
    const formId = typeof id === 'string' ? id : '';
    ReadingCard.track(this.context, formId);
    return formBindingData.createFormBindingData(ReadingCard.bindings(ReadingCard.read(this.context)));
  }

  onUpdateForm(formId: string): void {
    ReadingCard.update(this.context, formId);
  }

  onRemoveForm(formId: string): void {
    ReadingCard.forget(this.context, formId);
  }

  onAcquireFormState(_want: Want): formInfo.FormState {
    return formInfo.FormState.READY;
  }
}
